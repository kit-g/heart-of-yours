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
    // said once the coaches have been read, not while they are on their way
    final nobody = coaching.status == .loaded && coaching.coaches.isEmpty && coaching.blocks.isEmpty;

    return Scaffold(
      appBar: AppBar(
        title: Text(l.people),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(56),
          child: LogoStripe(),
        ),
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          // a name and its switches: across a tablet pane they end up too
          // far apart to read as one card
          return Align(
            alignment: .topCenter,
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
          );
        },
      ),
    );
  }
}
