package dev.askbox.askbox

import android.graphics.BitmapFactory
import android.os.SystemClock
import com.google.mlkit.genai.common.DownloadStatus
import com.google.mlkit.genai.common.FeatureStatus
import com.google.mlkit.genai.prompt.Generation
import com.google.mlkit.genai.prompt.GenerativeModel
import com.google.mlkit.genai.prompt.ImagePart
import com.google.mlkit.genai.prompt.TextPart
import com.google.mlkit.genai.prompt.generateContentRequest
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.embedding.engine.plugins.FlutterPlugin
import kotlinx.coroutines.tasks.await

/**
 * Text recognition through ML Kit (bundled Latin model), and language through
 * Gemini Nano in AICore (ML Kit GenAI Prompt API). Nothing here leaves the
 * device.
 *
 * Structured output on Android is compile-time (KSP over annotated Kotlin
 * classes), so a schema handed over at run time can only be asked for in the
 * prompt: [PlatformAnswer.schemaEnforced] is false, and Dart's check is the
 * only one.
 */
class AskboxPlugin : FlutterPlugin, AskboxHostApi {
  private val model: GenerativeModel by lazy { Generation.getClient() }

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    AskboxHostApi.setUp(binding.binaryMessenger, this)
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    AskboxHostApi.setUp(binding.binaryMessenger, null)
  }

  override suspend fun capabilities(): PlatformCapabilities {
    return PlatformCapabilities(
      language = languageState(),
      textRecognition = TextRecognitionState(available = true, engine = "ML Kit Latin v2"),
    )
  }

  private suspend fun languageState(): LanguageState {
    val status = try {
      model.checkStatus()
    } catch (error: Exception) {
      return LanguageState(state = "unavailable", reason = "aicore: ${error.message}", schemaEnforced = false, images = false)
    }
    return when (status) {
      FeatureStatus.AVAILABLE -> LanguageState(state = "available", model = "gemini-nano", contextTokens = 4000, schemaEnforced = false, images = true)
      FeatureStatus.DOWNLOADABLE -> LanguageState(state = "downloadable", schemaEnforced = false, images = true)
      FeatureStatus.DOWNLOADING -> LanguageState(state = "downloading", schemaEnforced = false, images = true)
      else -> LanguageState(state = "unavailable", reason = "deviceNotSupported", schemaEnforced = false, images = false)
    }
  }

  override suspend fun prepare(): LanguageState {
    when (languageState().state) {
      "downloadable" -> model.download().collect { status ->
        if (status is DownloadStatus.DownloadFailed) throw FlutterError("download", status.e.message)
      }
      "available" -> model.warmup()
    }
    return languageState()
  }

  override suspend fun recognizeText(image: ByteArray): PlatformText {
    val bitmap = BitmapFactory.decodeByteArray(image, 0, image.size) ?: throw FlutterError("image", "not an image")
    val start = SystemClock.elapsedRealtimeNanos()
    val read = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
      .process(InputImage.fromBitmap(bitmap, 0)).await()
    val width = bitmap.width.toDouble()
    val height = bitmap.height.toDouble()
    val lines = read.textBlocks.flatMap { it.lines }.map { line ->
      val box = line.boundingBox
      PlatformLine(
        text = line.text,
        confidence = line.confidence.toDouble(),
        left = (box?.left ?: 0) / width,
        top = (box?.top ?: 0) / height,
        width = (box?.width() ?: 0) / width,
        height = (box?.height() ?: 0) / height,
      )
    }
    return PlatformText(lines = lines, elapsedMicros = (SystemClock.elapsedRealtimeNanos() - start) / 1000)
  }

  override suspend fun generate(request: PlatformRequest): PlatformAnswer {
    if (languageState().state != "available") throw FlutterError("unavailable", "gemini-nano")
    val schema = request.schema
    val text = buildString {
      append(request.instructions)
      append("\n\n")
      append(request.prompt)
      if (schema != null) {
        append("\n\nAnswer with JSON only, no other words, matching this JSON Schema:\n")
        append(schema)
      }
    }
    val bitmap = request.image?.let { BitmapFactory.decodeByteArray(it, 0, it.size) }
    val start = SystemClock.elapsedRealtimeNanos()
    val response = model.generateContent(
      if (bitmap != null) {
        generateContentRequest(ImagePart(bitmap), TextPart(text)) {
          request.temperature?.let { temperature = it.toFloat() }
          request.maxOutputTokens?.let { maxOutputTokens = it.toInt() }
        }
      } else {
        generateContentRequest(TextPart(text)) {
          request.temperature?.let { temperature = it.toFloat() }
          request.maxOutputTokens?.let { maxOutputTokens = it.toInt() }
        }
      },
    )
    return PlatformAnswer(
      text = response.candidates.firstOrNull()?.text ?: "",
      elapsedMicros = (SystemClock.elapsedRealtimeNanos() - start) / 1000,
      schemaEnforced = false,
    )
  }
}
