import Flutter
import UIKit
import Vision

#if canImport(FoundationModels)
  import FoundationModels
#endif

/// Text recognition through Vision, and language through Foundation Models
/// (iOS 26+; images in a prompt from iOS 27). Nothing here leaves the device:
/// only `SystemLanguageModel`, never Private Cloud Compute.
public class AskboxPlugin: NSObject, FlutterPlugin, AskboxHostApi {
  public static func register(with registrar: FlutterPluginRegistrar) {
    AskboxHostApiSetup.setUp(binaryMessenger: registrar.messenger(), api: AskboxPlugin())
  }

  func capabilities() async throws -> PlatformCapabilities {
    return PlatformCapabilities(
      language: languageState(),
      textRecognition: TextRecognitionState(available: true, engine: "Vision accurate")
    )
  }

  func prepare() async throws -> LanguageState {
    #if canImport(FoundationModels)
      if #available(iOS 26.0, *), SystemLanguageModel.default.isAvailable {
        LanguageModelSession().prewarm()
      }
    #endif
    return languageState()
  }

  private func languageState() -> LanguageState {
    #if canImport(FoundationModels)
      if #available(iOS 26.0, *) {
        let model = SystemLanguageModel.default
        var name: String? = nil
        var context: Int64? = nil
        var images = false
        if #available(iOS 27.0, *) {
          name = model.variant.displayName
          context = Int64(model.contextSize)
          images = true
        }
        switch model.availability {
        case .available:
          return LanguageState(
            state: "available", model: name, contextTokens: context, schemaEnforced: true, images: images)
        case .unavailable(.deviceNotEligible):
          return LanguageState(state: "unavailable", reason: "deviceNotEligible", schemaEnforced: false, images: false)
        case .unavailable(.appleIntelligenceNotEnabled):
          return LanguageState(state: "unavailable", reason: "appleIntelligenceNotEnabled", schemaEnforced: false, images: false)
        case .unavailable(.modelNotReady):
          // the platform downloads it on its own; nothing to start
          return LanguageState(state: "downloading", reason: "modelNotReady", schemaEnforced: false, images: false)
        case .unavailable(let other):
          return LanguageState(state: "unavailable", reason: "\(other)", schemaEnforced: false, images: false)
        }
      }
    #endif
    return LanguageState(state: "unavailable", reason: "osTooOld", schemaEnforced: false, images: false)
  }

  func recognizeText(image: FlutterStandardTypedData) async throws -> PlatformText {
    guard let cgImage = UIImage(data: image.data)?.cgImage else {
      throw PigeonError(code: "image", message: "not an image", details: nil)
    }
    let start = DispatchTime.now()
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    try VNImageRequestHandler(cgImage: cgImage).perform([request])
    let lines = (request.results ?? []).compactMap { observation -> PlatformLine? in
      guard let best = observation.topCandidates(1).first else { return nil }
      let box = observation.boundingBox
      // Vision's origin is bottom left
      return PlatformLine(
        text: best.string, confidence: Double(best.confidence), left: box.minX, top: 1 - box.maxY,
        width: box.width, height: box.height)
    }
    return PlatformText(lines: lines, elapsedMicros: Self.micros(since: start))
  }

  func generate(request: PlatformRequest) async throws -> PlatformAnswer {
    #if canImport(FoundationModels)
      if #available(iOS 26.0, *) {
        guard SystemLanguageModel.default.isAvailable else {
          throw PigeonError(code: "unavailable", message: "\(SystemLanguageModel.default.availability)", details: nil)
        }
        let session = LanguageModelSession(instructions: request.instructions)
        var options = GenerationOptions(temperature: request.temperature)
        if let max = request.maxOutputTokens { options.maximumResponseTokens = Int(max) }
        let start = DispatchTime.now()
        guard let schemaJson = request.schema else {
          let response = try await session.respond(to: request.prompt, options: options)
          return PlatformAnswer(text: response.content, elapsedMicros: Self.micros(since: start), schemaEnforced: false)
        }
        let schema = try GenerationSchema(root: try SchemaBridge.dynamic(from: schemaJson), dependencies: [])
        let content: GeneratedContent
        if let data = request.image?.data {
          guard #available(iOS 27.0, *), let cgImage = UIImage(data: data)?.cgImage else {
            throw PigeonError(code: "unavailable", message: "images need iOS 27", details: nil)
          }
          content = try await session.respond(schema: schema, includeSchemaInPrompt: true, options: options) {
            request.prompt
            Attachment(cgImage)
          }.content
        } else {
          content = try await session.respond(
            to: request.prompt, schema: schema, includeSchemaInPrompt: true, options: options
          ).content
        }
        return PlatformAnswer(text: content.jsonString, elapsedMicros: Self.micros(since: start), schemaEnforced: true)
      }
    #endif
    throw PigeonError(code: "unavailable", message: "osTooOld", details: nil)
  }

  static func micros(since start: DispatchTime) -> Int64 {
    return Int64((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1000)
  }
}

#if canImport(FoundationModels)
  /// JSON Schema (the subset the Dart `Schema` writes) to Foundation Models'
  /// dynamic schema.
  @available(iOS 26.0, *)
  enum SchemaBridge {
    static func dynamic(from json: String) throws -> DynamicGenerationSchema {
      guard let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
        throw PigeonError(code: "schema", message: "not an object", details: nil)
      }
      var counter = 0
      return try convert(object, name: "Answer", counter: &counter)
    }

    private static func convert(_ node: [String: Any], name: String, counter: inout Int) throws
      -> DynamicGenerationSchema
    {
      let description = node["description"] as? String
      switch node["type"] as? String {
      case "object":
        let properties = node["properties"] as? [String: [String: Any]] ?? [:]
        let required = Set(node["required"] as? [String] ?? Array(properties.keys))
        let order = node["propertyOrder"] as? [String] ?? properties.keys.sorted()
        let members = try order.compactMap { key -> DynamicGenerationSchema.Property? in
          guard let value = properties[key] else { return nil }
          counter += 1
          return DynamicGenerationSchema.Property(
            name: key, description: value["description"] as? String,
            schema: try convert(value, name: "\(name)_\(key)_\(counter)", counter: &counter),
            isOptional: !required.contains(key) || (value["nullable"] as? Bool ?? false))
        }
        // an optional property written as null, never left out: a small model
        // leaves out what it may
        if #available(iOS 26.4, *) {
          return DynamicGenerationSchema(
            name: name, description: description, representNilExplicitlyInGeneratedContent: true, properties: members)
        }
        return DynamicGenerationSchema(name: name, description: description, properties: members)
      case "array":
        let items = node["items"] as? [String: Any] ?? [:]
        counter += 1
        return DynamicGenerationSchema(
          arrayOf: try convert(items, name: "\(name)_item_\(counter)", counter: &counter),
          minimumElements: node["minItems"] as? Int, maximumElements: node["maxItems"] as? Int)
      case "string":
        if let values = node["enum"] as? [String] {
          return DynamicGenerationSchema(name: name, description: description, anyOf: values)
        }
        return DynamicGenerationSchema(type: String.self, guides: [])
      case "integer":
        var guides: [GenerationGuide<Int>] = []
        if let min = node["minimum"] as? Int { guides.append(.minimum(min)) }
        if let max = node["maximum"] as? Int { guides.append(.maximum(max)) }
        return DynamicGenerationSchema(type: Int.self, guides: guides)
      case "number":
        var guides: [GenerationGuide<Double>] = []
        if let min = node["minimum"] as? Double { guides.append(.minimum(min)) }
        if let max = node["maximum"] as? Double { guides.append(.maximum(max)) }
        return DynamicGenerationSchema(type: Double.self, guides: guides)
      case "boolean":
        return DynamicGenerationSchema(type: Bool.self, guides: [])
      default:
        throw PigeonError(code: "schema", message: "unsupported type at \(name)", details: nil)
      }
    }
  }
#endif
