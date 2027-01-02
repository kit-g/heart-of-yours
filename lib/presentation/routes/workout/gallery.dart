part of 'workout.dart';

class GalleryPage extends StatefulWidget {
  final List<Media> media;
  final String? title;
  final int startingIndex;
  final VoidCallback? onTapTitle;

  /// When [media]'s photo was taken, as the caller knows it: a workout's
  /// start (#966). Null, or answering null, reads the photo's own stamp.
  final DateTime? Function(Media media)? dateOf;

  const new({
    super.key,
    required this.media,
    this.title,
    this.onTapTitle,
    this.startingIndex = 0,
    this.dateOf,
  });

  @override
  State<GalleryPage> createState() => _GalleryPageState();
}

class _GalleryPageState extends State<GalleryPage> {
  late final CarouselController _controller;
  final _currentIndex = ValueNotifier(0);

  @override
  void initState() {
    super.initState();

    _currentIndex.value = widget.startingIndex;
    _controller = CarouselController(initialItem: widget.startingIndex);
    _controller.addListener(_indexListener);
  }

  DateTime? _dateOf(Media media) => widget.dateOf?.call(media) ?? media.timestamp;

  @override
  void dispose() {
    _controller
      ..removeListener(_indexListener)
      ..dispose();
    _currentIndex.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :appBarTheme, :carouselViewTheme) = Theme.of(context);
    const overlay = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: .light,
      statusBarBrightness: .dark, // iOS
      systemNavigationBarColor: Colors.black,
      systemNavigationBarIconBrightness: .light,
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlay,
      child: Theme(
        data: ThemeData(
          scaffoldBackgroundColor: Colors.black,
          appBarTheme: const AppBarTheme(backgroundColor: Colors.black),
          textTheme: textTheme,
          carouselViewTheme: carouselViewTheme,
        ),
        child: Scaffold(
          appBar: AppBar(
            leading: IconButton(
              tooltip: L.of(context).close,
              onPressed: Navigator.of(context).pop,
              color: Colors.white,
              icon: const Icon(Icons.close_rounded),
            ),
            title: ValueListenableBuilder<int>(
              valueListenable: _currentIndex,
              builder: (_, page, _) {
                switch (widget.title) {
                  case String t:
                    return GestureDetector(
                      onTap: widget.onTapTitle,
                      child: Text(
                        t,
                        style: const TextStyle(color: Colors.white),
                      ),
                    );
                  case null:
                    final currentlyShown = widget.media[page];
                    return switch (_dateOf(currentlyShown)) {
                      DateTime date => Text(
                        L.of(context).fullDate(date),
                        style: const TextStyle(color: Colors.white),
                      ),
                      null => const SizedBox.shrink(),
                    };
                }
              },
            ),
          ),
          body: CarouselView.weighted(
            flexWeights: [8],
            controller: _controller,
            children: widget.media.map(
              (file) {
                return AppImage(
                  url: file.link,
                  bytes: file.bytes,
                  fit: .cover,
                  semanticLabel: switch (_dateOf(file)) {
                    DateTime date => L.of(context).progressPhotoLabel(L.of(context).fullDate(date)),
                    null => null,
                  },
                );
              },
            ).toList(),
          ),
        ),
      ),
    );
  }

  /// listens to carousel scrolling and calculates which page is currently in viewport
  void _indexListener() {
    final position = _controller.position;
    if (position.hasPixels && widget.media.isNotEmpty) {
      // calculate the index by rounding the current pixel offset divided by the item extent
      // use viewportDimension as item extent is dynamic in CarouselView
      // and kept to the photos there are: a bounce past either end is no photo
      final index = (position.pixels / position.viewportDimension).round();
      _currentIndex.value = index.clamp(0, widget.media.length - 1);
    }
  }
}
