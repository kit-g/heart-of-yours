part of 'settings.dart';

/// The people this account has to do with (#819): its coaches, what each one
/// sees, the way to write to and leave them, and whoever it blocked. A page of
/// Settings' own and not a corner of Features, because a relationship is
/// managed, not switched: it is here whatever Your coach's switch says, so
/// leaving a coach never needs coaching turned back on.
class const PeoplePage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, colorScheme: ColorScheme(:onSurfaceVariant)) = Theme.of(context);
    final coaching = Coaching.watch(context);
    // said once both the coaches and the blocks have been read, never while
    // either is on its way or after either read failed
    final nobody =
        coaching.status == .loaded && coaching.blocksRead && coaching.coaches.isEmpty && coaching.blocks.isEmpty;

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: _impliesBack(context),
        title: Text(l.people),
        bottom: const PreferredSize(
          preferredSize: .fromHeight(56),
          child: LogoStripe(),
        ),
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          // a name and its switches: across a tablet pane they end up too
          // far apart to read as one card
          return Align(
            alignment: .topCenter,
            child: _InkInset(
              inset: constraints.maxWidth - readableWidth,
              child: SizedBox(
                width: math.min(constraints.maxWidth, readableWidth),
                child: SingleChildScrollView(
                  padding: const .symmetric(vertical: 16),
                  child: Column(
                    crossAxisAlignment: .stretch,
                    children: [
                      if (coaching.coaches.isNotEmpty)
                        Padding(
                          padding: const .fromLTRB(16, 0, 16, 8),
                          child: Semantics(
                            header: true,
                            child: Text(l.peopleCoaches, style: textTheme.titleMedium),
                          ),
                        ),
                      // built with nobody in it too: it reads the coaches,
                      // which with the switch off nothing else does
                      const Padding(padding: .symmetric(horizontal: 16), child: _YourCoaches()),
                      switch (coaching.status) {
                        .idle || .loading when coaching.coaches.isEmpty => const Padding(
                          padding: .all(16),
                          child: Center(child: CircularProgressIndicator.adaptive()),
                        ),
                        .failed => Padding(
                          padding: const .fromLTRB(16, 0, 16, 16),
                          child: Row(
                            spacing: 12,
                            children: [
                              Expanded(
                                child: Text(
                                  l.peopleFailed,
                                  style: textTheme.bodyMedium?.copyWith(color: onSurfaceVariant),
                                ),
                              ),
                              QuietButton(
                                key: AppKeys.peopleRetry,
                                onPressed: () => Coaching.of(context).load(),
                                child: Text(l.retry),
                              ),
                            ],
                          ),
                        ),
                        .idle || .loading || .loaded => const SizedBox.shrink(),
                      },
                      // a block made from an invitation outlives a no to it
                      const BlockedPeople(),
                      if (nobody)
                        Padding(
                          padding: const .symmetric(horizontal: 16),
                          child: Text(l.peopleEmpty, style: textTheme.bodyMedium?.copyWith(color: onSurfaceVariant)),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
