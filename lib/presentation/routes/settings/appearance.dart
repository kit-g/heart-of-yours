part of 'settings.dart';

/// The theme and its preset: a section of the list in one column, a page of
/// its own beside it (#897).
class const _AppearanceControls() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return const Column(
      crossAxisAlignment: .stretch,
      children: [
        Padding(
          padding: .symmetric(horizontal: 16.0),
          child: _ThemeModePicker(),
        ),
        SizedBox(height: 16),
        // no page padding: the swatch strip scrolls to the screen edge and
        // carries the inset itself
        _PresetPicker(),
      ],
    );
  }
}

/// How the screens show themselves (#609, #620). History's view and the
/// exercise picker's grouping are also switched, and remembered, from those
/// screens themselves.
class const _ScreensControls() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final L(:historyDensity, :historyDensityFull, :historyDensityCompact) = L.of(context);
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        const _HistoryViewPicker(),
        // how History's list draws a workout (#611)
        _ScreenChoiceRow<HistoryDensity>(
          key: AppKeys.historyDensitySetting,
          title: historyDensity,
          read: (preferences) => preferences.historyDensity,
          write: (preferences, density) => preferences.setHistoryDensity(density),
          labels: {
            .full: historyDensityFull,
            .compact: historyDensityCompact,
          },
        ),
        const _PickerGroupingPicker(),
      ],
    );
  }
}

/// Appearance beside the list (#897): the theme, its preset and how the
/// screens show themselves, which in one column are the list's first two
/// sections.
class const AppearancePage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final L(:appearance, :screens) = L.of(context);
    return _SettingsSubpage(
      key: AppKeys.appearancePage,
      title: appearance,
      children: [
        const _AppearanceControls(),
        const SizedBox(height: 24),
        _Section(title: screens, children: const [_ScreensControls()]),
      ],
    );
  }
}

/// A settings page of controls: its title over the stripe the list wears,
/// and the controls in one column capped as the list's are.
class _SettingsSubpage extends StatelessWidget {
  final String title;
  final List<Widget> children;

  const new({super.key, required this.title, required this.children});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: _impliesBack(context),
        title: Text(title),
        bottom: const PreferredSize(
          preferredSize: .fromHeight(56),
          child: LogoStripe(),
        ),
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final inset = math.max(0.0, (constraints.maxWidth - _maxWidth) / 2);
          return ListTileTheme.merge(
            shape: _rowShape(inset),
            child: ListView(
              padding: .fromLTRB(inset, 16, inset, 24),
              children: children,
            ),
          );
        },
      ),
    );
  }
}

/// The rows that stand for the list's controls while it is beside a page
/// (#897): Appearance, Units and, where there is a health store, Health.
class const _PageRows({
  required final VoidCallback onAppearance,
  required final VoidCallback onUnits,
  required final VoidCallback onHealth,
  final SettingsRow? selected,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final L(:appearance, :units, :health) = L.of(context);
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        ListTile(
          key: AppKeys.appearanceRow,
          leading: const Icon(Icons.palette_outlined),
          title: Text(appearance),
          // the pane opens on it, so it is the one marked until another is
          selected: selected == null || selected == .appearance,
          onTap: onAppearance,
        ),
        ListTile(
          key: AppKeys.unitsRow,
          leading: const Icon(Icons.straighten_rounded),
          title: Text(units),
          selected: selected == .units,
          onTap: onUnits,
        ),
        // absent where the health block is: there is nothing to open
        if (healthSettingsShown(Health.watch(context)))
          ListTile(
            key: AppKeys.healthRow,
            leading: const Icon(Icons.favorite_border_rounded),
            title: Text(health),
            selected: selected == .health,
            onTap: onHealth,
          ),
      ],
    );
  }
}
