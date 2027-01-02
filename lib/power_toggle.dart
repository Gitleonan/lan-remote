/// Power-button toggle logic, isolated from the remote UI so it can be
/// unit-tested without a TV.
///
/// The TV's real power state comes from the Companion protocol
/// (`SystemStatus` events / `FetchAttentionState`) when tvOS provides it.
/// When it does not, we infer from the last Wake/Sleep action this app sent,
/// which the native side persists across restarts. With no information at
/// all while connected, the TV is assumed awake, so a tap sends Sleep.
enum TvPower { awake, asleep, unknown }

/// Parse the native `powerState` state field ("awake" / "asleep" / other).
TvPower parseTvPower(Object? value) => switch (value) {
      'awake' => TvPower.awake,
      'asleep' => TvPower.asleep,
      _ => TvPower.unknown,
    };

/// Infer power from the last persisted action ("Wake" / "Sleep").
TvPower inferTvPower(Object? lastPowerAction) => switch (lastPowerAction) {
      'Wake' => TvPower.awake,
      'Sleep' => TvPower.asleep,
      _ => TvPower.unknown,
    };

/// Effective power: real protocol state wins over local inference.
TvPower effectiveTvPower({Object? reported, Object? lastPowerAction}) {
  final real = parseTvPower(reported);
  return real != TvPower.unknown ? real : inferTvPower(lastPowerAction);
}

/// The HID key a single power tap should send next.
String nextPowerKey(TvPower power) =>
    power == TvPower.asleep ? 'Wake' : 'Sleep';

/// Power state to assume right after [key] was sent (optimistic UI).
TvPower powerAfterKey(String key) =>
    key == 'Wake' ? TvPower.awake : TvPower.asleep;
