# Where the sounds come from

All four sounds in Nostr Writer are computed on the author's Mac by
[`Soundscape.swift`](../mac/Packages/WriterFoundation/Sources/WriterFoundation/Soundscape.swift).
The app ships no audio files, downloads none and never opens a microphone.

| Sound | Made from | Recording | Licence |
|---|---|---|---|
| Tick | Short damped tones, alternating like a clock | none | project's own |
| Rain | Filtered noise with single drops | none | project's own |
| Café | A murmur of voice-like resonances without words, distant cups and room tone | none, so no real voices | project's own |
| Brown noise | Filtered noise without a constant offset | none | project's own |

A fixed seed makes every loop reproducible. The tests check level, headroom,
constant offset and that the end of each loop runs into its beginning.
