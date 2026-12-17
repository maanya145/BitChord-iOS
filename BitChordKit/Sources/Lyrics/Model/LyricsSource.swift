import BitChordCore

/// The databases `LyricsRepository` can ask, in the order it asks them.
///
/// The enum itself (cases, `label`, `detail`, `wordSynced`, `legacySources`) lives in Core,
/// because `AppSettings` persists the enabled set and the order by these names. This alias
/// keeps `Lyrics.LyricsSource` spelling the same type, so settings pass straight through
/// without a raw-value round trip.
public typealias LyricsSource = BitChordCore.LyricsSource
