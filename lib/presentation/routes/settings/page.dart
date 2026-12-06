part of 'settings.dart';

/// Widest the settings list gets; beyond it the page centres it.
const _maxWidth = 640.0;

class SettingsPage extends StatelessWidget with HasHaptic {
  final VoidCallback onAccountManagement;
  final VoidCallback onImportData;
  final VoidCallback onExportData;
  final VoidCallback onWhatsNew;
  final VoidCallback onRestTimers;

  /// What reaches the person by push (#554), while the push client runs.
  final VoidCallback onPushSettings;

  /// The account's devices and letting one in (#555), where device keys run.
  final VoidCallback onYourDevices;
  final VoidCallback onFeatures;
  final VoidCallback onPeople;
  final VoidCallback onDeveloperApi;

  /// Where the app goes once an anonymous session's data is erased.
  final VoidCallback onErased;

  const new({
    super.key,
    required this.onAccountManagement,
    required this.onImportData,
    required this.onExportData,
    required this.onWhatsNew,
    required this.onRestTimers,
    required this.onPushSettings,
    required this.onYourDevices,
    required this.onFeatures,
    required this.onPeople,
    required this.onDeveloperApi,
    required this.onErased,
  });

  @override
  Widget build(BuildContext context) {
    final L(
      :aboutApp,
      :whatsNew,
      :accountControl,
      :appearance,
      :distanceUnit,
      :firstWeekday,
      :imperial,
      :metric,
      :restTimers,
      :features,
      :people,
      :settings,
      :units,
      :weightUnit,
      :leaveFeedback,
      :cancel,
      :toFeedback,
      :leaveFeedbackBody,
      :importData,
      :exportData,
      :eraseData,
      :yourData,
      :account,
      :app,
      :developerApi,
      :yourDevices,
      :screens,
      :historyDensity,
      :historyDensityFull,
      :historyDensityCompact,
    ) = L.of(
      context,
    );

    final ThemeData(
      :textTheme,
      colorScheme: ColorScheme(
        :brightness,
        secondaryContainer: logoColor,
        :outlineVariant,
        :primaryContainer,
        :onPrimaryContainer,
        :primary,
        :error,
      ),
    ) = Theme.of(
      context,
    );

    final heart = AppTheme.of(context).heart();
    // Import, feedback and the account itself all go through the server, so
    // they want an account. Absent rather than dead while the session is
    // anonymous — the profile's no-account dialog is the one place that says
    // why, and a row that fails on tap would only be a reminder in disguise.
    // The one row the anonymous session has instead is the erase: with no
    // account to delete, this is how everything the device holds goes.
    // Export is the row both sessions share: it reads the device, not the
    // server, so it owes nothing to an account.
    final isAnonymous = Auth.watch(context).isAnonymous;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarIconBrightness: switch (brightness) {
          .dark => .light,
          .light => .dark,
        },
        statusBarBrightness: brightness,
      ),
      child: SafeArea(
        child: Scaffold(
          appBar: AppBar(
            centerTitle: true,
            title: Stack(
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(settings),
                    const SizedBox(width: 8),
                    const Icon(Icons.settings_rounded),
                  ],
                ),
              ],
            ),
            bottom: const PreferredSize(
              preferredSize: Size.fromHeight(56),
              child: LogoStripe(),
            ),
          ),
          // Capped and centred: every row here is a label with its control
          // at the far edge, and on a landscape iPad that edge was 1100pt away
          // — a switch nobody would connect to its name. Padding rather than a
          // narrowed box, so the page still scrolls from its whole width.
          body: LayoutBuilder(
            builder: (context, constraints) => ListView(
              padding: .symmetric(horizontal: math.max(0, (constraints.maxWidth - _maxWidth) / 2)),
              children: [
                const SizedBox(height: 8),
                _Section(
                  title: appearance,
                  children: const [
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: 16.0),
                      child: _ThemeModePicker(),
                    ),
                    SizedBox(height: 16),
                    // no page padding: the swatch strip scrolls to the screen
                    // edge and carries the inset itself
                    _PresetPicker(),
                  ],
                ),
                const SizedBox(height: 24),
                // how the screens show themselves (#609, #620); History's view
                // and the exercise picker's grouping are also switched, and
                // remembered, from those screens themselves
                _Section(
                  title: screens,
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
                ),
                const SizedBox(height: 24),
                _Section(
                  title: units,
                  children: [
                    // Preferences loads from disk without being awaited at startup,
                    // and its unit fields are `late` — reading one before
                    // [Preferences.isInitialized] throws (same hazard as
                    // goals/row.dart), so both pickers hold back until it lands;
                    // the Selector brings us straight back when it does.
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16.0),
                      child: Selector<Preferences, MeasurementUnit?>(
                        selector: (_, provider) => switch (provider.isInitialized) {
                          true => provider.weightUnit,
                          false => null,
                        },
                        builder: (_, weight, _) {
                          return switch (weight) {
                            null => const SizedBox.shrink(),
                            MeasurementUnit value => FixedLengthSettingPicker<MeasurementUnit>(
                              title: weightUnit,
                              value: value,
                              onValueChanged: (unit) {
                                buzz();
                                if (unit != null) {
                                  Preferences.of(context).setWeightUnit(unit);
                                }
                              },
                              labels: {
                                .imperial: imperial,
                                .metric: metric,
                              },
                            ),
                          };
                        },
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16.0),
                      child: Selector<Preferences, MeasurementUnit?>(
                        selector: (_, provider) => switch (provider.isInitialized) {
                          true => provider.distanceUnit,
                          false => null,
                        },
                        builder: (_, distance, _) {
                          return switch (distance) {
                            null => const SizedBox.shrink(),
                            MeasurementUnit value => FixedLengthSettingPicker<MeasurementUnit>(
                              title: distanceUnit,
                              value: value,
                              onValueChanged: (unit) {
                                buzz();
                                if (unit != null) {
                                  Preferences.of(context).setDistanceUnit(unit);
                                }
                              },
                              labels: {
                                .imperial: imperial,
                                .metric: metric,
                              },
                            ),
                          };
                        },
                      ),
                    ),
                    // Not a unit, but the same kind of regional convention, and
                    // the same rule: the locale's until the user picks (#339).
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16.0),
                      child: Selector<Preferences, int?>(
                        selector: (_, provider) => switch (provider.isInitialized) {
                          true => provider.firstWeekday,
                          false => null,
                        },
                        builder: (context, first, _) {
                          return switch (first) {
                            null => const SizedBox.shrink(),
                            int value => FixedLengthSettingPicker<int>(
                              title: firstWeekday,
                              value: value,
                              onValueChanged: (day) {
                                buzz();
                                if (day != null) {
                                  Preferences.of(context).setFirstWeekday(day);
                                }
                              },
                              // its short name on the segment, the whole
                              // name read out
                              labels: {
                                for (final day in _weekStarts(value)) day: _weekday(context, day, DateFormat.E),
                              },
                              spoken: {
                                for (final day in _weekStarts(value)) day: _weekday(context, day, DateFormat.EEEE),
                              },
                            ),
                          };
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                // owns its own header — the whole block is absent on platforms
                // with no health store, and a header over nothing would lie
                const HealthSettings(),
                const SizedBox(height: 24),
                _Section(
                  title: yourData,
                  children: [
                    // without an account it reads Heart's own JSON export (#329)
                    ListTile(
                      leading: const Icon(Icons.upload_file_rounded),
                      title: Text(importData),
                      onTap: onImportData,
                    ),
                    ListTile(
                      key: AppKeys.exportData,
                      leading: const Icon(Icons.file_download_rounded),
                      title: Text(exportData),
                      onTap: onExportData,
                    ),
                    if (isAnonymous)
                      ListTile(
                        key: AppKeys.eraseData,
                        leading: Icon(Icons.delete_forever_rounded, color: error),
                        title: Text(eraseData, style: textTheme.bodyLarge?.copyWith(color: error)),
                        onTap: () => _onEraseData(context),
                      ),
                  ],
                ),
                const SizedBox(height: 24),
                if (!isAnonymous) ...[
                  _Section(
                    title: account,
                    children: [
                      ListTile(
                        leading: const Icon(Icons.manage_accounts_rounded),
                        title: Text(accountControl),
                        onTap: onAccountManagement,
                      ),
                      // the developer API's tokens (#271): under the account
                      // because a token is the account, read by its own tools
                      ListTile(
                        key: AppKeys.developerApi,
                        leading: const Icon(Icons.key_rounded),
                        title: Text(developerApi),
                        onTap: onDeveloperApi,
                      ),
                      // where coaching's encryption keys run (#555): a device
                      // is let in by one the account already has
                      if (pushesOn(context, listen: true) && DeviceKeys.of(context).supported)
                        ListTile(
                          key: AppKeys.yourDevices,
                          leading: const Icon(Icons.devices_rounded),
                          title: Text(yourDevices),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: onYourDevices,
                        ),
                    ],
                  ),
                  const SizedBox(height: 24),
                ],
                _Section(
                  title: app,
                  children: [
                    // the opt-in features, on a page of their own (#226)
                    ListTile(
                      key: AppKeys.features,
                      leading: const Icon(Icons.extension_outlined),
                      title: Text(features),
                      onTap: onFeatures,
                    ),
                    // the account's coaches and whoever it blocked (#819)
                    _PeopleRow(onPeople: onPeople),
                    _NotificationsRow(onPushSettings: onPushSettings),
                    // absent until there is a timer to list, or default rest
                    // (#174) to adjust: an entry that can only open onto an
                    // empty page is a dead end
                    Selector2<Timers, Preferences, bool>(
                      selector: (_, timers, preferences) => timers.isNotEmpty || preferences.isOn(.defaultRest),
                      builder: (_, any, _) {
                        return switch (any) {
                          true => ListTile(
                            key: AppKeys.restTimers,
                            leading: const Icon(Icons.timer_outlined),
                            title: Text(restTimers),
                            onTap: onRestTimers,
                          ),
                          false => const SizedBox.shrink(),
                        };
                      },
                    ),
                    const _LockScreenWorkoutSwitch(),
                    ListTile(
                      leading: const Icon(Icons.info_outline_rounded),
                      title: Text(aboutApp),
                      onTap: () {
                        final info = AppInfo.of(context);

                        showAboutDialog(
                          context: context,
                          applicationVersion: info.fullVersion,
                          applicationName: AppConfig.of(context).appName,
                          // without one the dialog keeps the icon's slot anyway,
                          // and the name sat indented over an empty gap
                          applicationIcon: const _AppMark(),
                        );
                      },
                    ),
                    Builder(
                      builder: (context) {
                        // the dot (#216) while What's new holds unread notes; it
                        // goes when the page opens
                        final unread = WhatsNewBadge.watch(context).unread;
                        return ListTile(
                          key: AppKeys.whatsNew,
                          leading: const Icon(Icons.update_rounded),
                          title: Text(
                            whatsNew,
                            semanticsLabel: switch (unread) {
                              true => L.of(context).whatsNewUnread,
                              false => null,
                            },
                          ),
                          trailing: switch (unread) {
                            true => Badge(smallSize: 8, backgroundColor: Theme.of(context).colorScheme.tertiary),
                            false => null,
                          },
                          onTap: onWhatsNew,
                        );
                      },
                    ),
                    if (feedbackOpener(context) case final VoidCallback openFeedback)
                      ListTile(
                        leading: const Icon(Icons.feedback_rounded),
                        title: Text('$leaveFeedback $heart'),
                        onTap: () {
                          showBrandedDialog(
                            context,
                            title: Text(leaveFeedback),
                            icon: Icon(
                              Icons.feedback_rounded,
                              color: onPrimaryContainer,
                            ),
                            content: Text(
                              leaveFeedbackBody(AppTheme.of(context).heart()),
                              textAlign: TextAlign.center,
                            ),
                            actions: [
                              PrimaryButton.wide(
                                backgroundColor: outlineVariant.withValues(alpha: .5),
                                child: Center(
                                  child: Text(cancel),
                                ),
                                onPressed: () {
                                  Navigator.of(context, rootNavigator: true).pop();
                                },
                              ),
                              const SizedBox(height: 8),
                              PrimaryButton.wide(
                                backgroundColor: primaryContainer,
                                child: Center(
                                  child: Text(toFeedback),
                                ),
                                onPressed: () {
                                  Navigator.of(context, rootNavigator: true).pop();
                                  openFeedback();
                                },
                              ),
                            ],
                          );
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The same shape as account deletion's first dialog (account.dart): one
  /// confirmation, explicit about what goes, the destructive action in the
  /// error container. No password step — there is no credential to check an
  /// anonymous session against, and nothing on a server to protect.
  Future<void> _onEraseData(BuildContext context) {
    final ThemeData(:colorScheme) = Theme.of(context);
    final L(
      :eraseDataTitle,
      :eraseDataBody,
      :eraseDataCancelMessage,
      :eraseDataConfirmMessage,
    ) = L.of(
      context,
    );

    return showBrandedDialog(
      context,
      title: Text(
        eraseDataTitle,
        textAlign: TextAlign.center,
      ),
      content: Text(
        eraseDataBody,
        textAlign: TextAlign.center,
      ),
      icon: Icon(
        Icons.delete_forever_rounded,
        color: colorScheme.error,
      ),
      actions: [
        _EraseDataActions(
          keepCopy: eraseDataCancelMessage,
          eraseCopy: eraseDataConfirmMessage,
          onErase: () {
            Navigator.of(context, rootNavigator: true).pop();
            _erase(context);
          },
        ),
      ],
    );
  }

  /// The same pair as the profile's log-out — theme is provided above
  /// heart_state's fan-out — with the wipe in between; then back to the
  /// profile, which is where a fresh session lands.
  Future<void> _erase(BuildContext context) async {
    buzz();
    AppTheme.of(context).onSignOut();
    await eraseState(context);
    if (!context.mounted) return;
    onErased();
  }
}

/// The erase-my-data dialog's two actions: a neutral fill for keeping the
/// data, the error container for the wipe.
///
/// A widget rather than two buttons built where the dialog is opened, for the
/// reason the profile's no-account actions are: the fills come from the theme
/// the dialog is *showing* under, so a dark-mode flip while it is open
/// repaints them instead of leaving a light fill under dark-mode ink.
class _EraseDataActions extends StatelessWidget {
  final String keepCopy;
  final String eraseCopy;
  final VoidCallback onErase;

  const new({required this.keepCopy, required this.eraseCopy, required this.onErase});

  @override
  Widget build(BuildContext context) {
    final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
    return Column(
      spacing: 8,
      children: [
        PrimaryButton.wide(
          backgroundColor: colorScheme.surfaceContainerHighest,
          child: Center(
            child: Text(keepCopy),
          ),
          onPressed: () {
            Navigator.of(context, rootNavigator: true).pop();
          },
        ),
        PrimaryButton.wide(
          key: AppKeys.eraseDataConfirm,
          backgroundColor: colorScheme.errorContainer,
          onPressed: onErase,
          child: Center(
            child: Text(
              eraseCopy,
              style: textTheme.bodyMedium?.copyWith(color: colorScheme.onErrorContainer),
            ),
          ),
        ),
      ],
    );
  }
}

/// A titled group of settings rows.
///
/// The title is a real header to assistive tech, so a screen reader can jump
/// section to section instead of row by row.
/// The opt-in for the workout on the lock screen (#133): the Live Activity
/// on iOS, the workout notification on Android. Off until turned on.
///
/// Absent rather than dead where there is nothing to show it on — the web,
/// the desktop, an iPad, iOS below 16.2. Turning it on for Android asks for
/// the notification permission it needs, if it was never granted; iOS asks
/// its own question the first time the activity reaches the lock screen.
class _LockScreenWorkoutSwitch extends StatefulWidget {
  const new();

  @override
  State<_LockScreenWorkoutSwitch> createState() => _LockScreenWorkoutSwitchState();
}

class _LockScreenWorkoutSwitchState extends State<_LockScreenWorkoutSwitch> {
  /// Asked once: the answer is a fact about the device, and a new future on
  /// every rebuild would blank the row each time the switch is flipped.
  late final Future<bool> _supported = switch ((kIsWeb, ongoingWorkoutSurface(Theme.of(context).platform))) {
    (false, OngoingWorkoutSurface surface) => surface.isSupported(),
    _ => Future.value(false),
  };

  @override
  Widget build(BuildContext context) {
    final L(:lockScreenWorkout, :lockScreenWorkoutSubtitle) = L.of(context);
    final preferences = Preferences.watch(context);
    final ThemeData(
      :platform,
      colorScheme: ColorScheme(:tertiaryContainer, :onTertiaryContainer, :outlineVariant),
    ) = Theme.of(
      context,
    );

    return FutureBuilder<bool>(
      future: _supported,
      builder: (context, snapshot) {
        return switch (snapshot.data) {
          true => SwitchListTile.adaptive(
            secondary: const Icon(Icons.screen_lock_portrait_rounded),
            title: Text(lockScreenWorkout),
            subtitle: Text(lockScreenWorkoutSubtitle),
            value: preferences.lockScreenWorkout,
            // the accent as a fill, like PrimaryButton — not the platform's
            // green; and a hairline track, so "off" is still a visible control
            activeTrackColor: tertiaryContainer,
            activeThumbColor: onTertiaryContainer,
            inactiveTrackColor: outlineVariant,
            onChanged: (on) {
              preferences.lockScreenWorkout = on;
              if (on && platform == .android) ensureNotificationPermission(platform);
            },
          ),
          _ => const SizedBox.shrink(),
        };
      },
    );
  }
}

/// The way to the system's notification settings, its icon saying whether
/// they are on.
///
/// Its own widget so the permission is asked when the row is built, not when
/// the page is. The page is a lazy list: built by the page, the check ran for
/// a row that might never appear, and where the plugin is absent (a widget
/// test) its failure had nobody listening — a crash of the test, surfaced the
/// moment the Features section pushed this row below the first screen.
///
/// While the push client runs (#554) it opens the app's own page instead, which
/// lists what reaches the person and keeps the way to the system's settings at
/// its top. Off, the row is what it was before pushes were built.
class const _NotificationsRow({required final VoidCallback onPushSettings}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final L(:notificationSettings) = L.of(context);
    if (pushesOn(context, listen: true)) {
      return ListTile(
        key: AppKeys.pushSettings,
        leading: const Icon(Icons.notifications_rounded),
        title: Text(notificationSettings),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: onPushSettings,
      );
    }
    return FutureBuilder<bool>(
      future: hasNotificationsPermission(Theme.of(context).platform),
      builder: (context, snapshot) {
        return ListTile(
          leading: switch (snapshot.hasData && (snapshot.data ?? false)) {
            true => const Icon(Icons.edit_notifications_rounded),
            false => const Icon(Icons.notifications_off_rounded),
          },
          title: Text(notificationSettings),
          onTap: () {
            AppSettings.openAppSettings(type: AppSettingsType.notification, asAnotherTask: true);
          },
        );
      },
    );
  }
}

/// The app's mark as the home screen shows it — a white heart on the accent
/// disc — drawn from the brand heart rather than a launcher bitmap, so it
/// follows the preset and both brightnesses.
class const _AppMark() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final ColorScheme(:primary, :onPrimary) = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: Container(
        width: 48,
        height: 48,
        padding: const .all(12),
        decoration: BoxDecoration(color: primary, shape: .circle),
        child: Image.asset('assets/icons/heart.png', color: onPrimary),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  final String title;
  final List<Widget> children;

  const new({required this.title, required this.children});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: .start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16.0),
          child: Semantics(
            header: true,
            child: Text(title, style: Theme.of(context).textTheme.titleMedium),
          ),
        ),
        const SizedBox(height: 8),
        ...children,
      ],
    );
  }
}

/// The days a week can start on, in calendar order from Saturday: the three
/// the world actually uses, and [current] too when its locale starts
/// elsewhere, so the control always shows what is in force.
List<int> _weekStarts(int current) {
  return {DateTime.saturday, DateTime.sunday, DateTime.monday, current}.toList()
    ..sort((a, b) => (a - DateTime.saturday + 7) % 7 - (b - DateTime.saturday + 7) % 7);
}

/// A weekday's name in the app's language, as [format] writes it.
String _weekday(BuildContext context, int weekday, DateFormat Function(String? locale) format) {
  // any week will do: 1 January 2024 was a Monday, so its day is the weekday
  return format(L.of(context).localeName).format(DateTime(2024, 1, weekday));
}

/// One screen choice as a settings row (#609, #611): the stored choice in a
/// segmented control, nothing until the preferences are read.
class _ScreenChoiceRow<T extends Object> extends StatelessWidget with HasHaptic {
  final String title;
  final T Function(Preferences) read;
  final void Function(Preferences, T) write;
  final Map<T, String> labels;

  const new({
    super.key,
    required this.title,
    required this.read,
    required this.write,
    required this.labels,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const .symmetric(horizontal: 16.0),
      child: Selector<Preferences, T?>(
        selector: (_, provider) => switch (provider.isInitialized) {
          true => read(provider),
          false => null,
        },
        builder: (context, value, _) {
          return switch (value) {
            null => const SizedBox.shrink(),
            final T value => FixedLengthSettingPicker<T>(
              title: title,
              value: value,
              onValueChanged: (picked) {
                buzz();
                if (picked != null) write(Preferences.of(context), picked);
              },
              labels: labels,
            ),
          };
        },
      ),
    );
  }
}

/// Settings' way to People (#819): there while Your coach is on, or while it
/// is off with someone still to leave or unblock. Otherwise an entry that can
/// only open onto an empty page is a dead end. With the switch off nothing
/// else reads the coaches or the blocks, so the row asks for them itself, and
/// only once an invitation has asked about a coach: never invited, coaching
/// is a feature never built here.
class _PeopleRow extends StatefulWidget {
  final VoidCallback onPeople;

  const new({required this.onPeople});

  @override
  State<_PeopleRow> createState() => _PeopleRowState();
}

class _PeopleRowState extends State<_PeopleRow> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      switch (Preferences.of(context).featureAnswer(.yourCoach)) {
        case .unasked || .on:
          // on, coaching reads them where it lives
          return;
        case .pending || .off:
          final coaching = Coaching.of(context);
          if (coaching.status == .idle || coaching.status == .failed) unawaited(coaching.load());
          if (!coaching.blocksRead) unawaited(coaching.loadBlocks().catchError((_) {}));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Selector2<Preferences, Coaching, bool>(
      selector: (_, preferences, coaching) {
        return preferences.isOn(.yourCoach) || coaching.hasCoach || coaching.blocks.isNotEmpty;
      },
      builder: (context, any, _) {
        return switch (any) {
          true => ListTile(
            key: AppKeys.people,
            leading: const Icon(Icons.group_outlined),
            title: Text(L.of(context).people),
            onTap: widget.onPeople,
          ),
          false => const SizedBox.shrink(),
        };
      },
    );
  }
}
