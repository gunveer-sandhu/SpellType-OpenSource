# From keystroke to acceptance

1. [Input events](../Sources/SpellType/InputEvents) observe typing and focus.
   [Application runtime](../Sources/SpellType/Application/Runtime) routes that
   activity to the applicable writing surface.
2. [Surface adapters](../Sources/SpellType/SurfaceAdapters) establish what the
   host field contains and where a suggestion can appear. [Product adapters](../Sources/SpellType/ProductAdapters)
   select the context appropriate to a chat, email, or document.
   [Writing adapters](../Sources/SpellType/WritingAdapters) format it for the
   raw continuation model.
3. [Model runtime](../Sources/SpellType/Model) encodes the prompt, reuses eligible
   cached state, and generates locally. [Autocomplete](../Sources/SpellType/AutoComplete)
   decides whether the result is current, how much fits, and which units Tab can
   accept. The surface performs the authorized render or insertion.
4. Tab immediately advances the visible suggestion through complete acceptance
   units. The session tracks one optional continuation ahead. Matching manual
   typing consumes the visible ghost text reversibly. A surface change or stale
   model result can invalidate the proposed display before it reaches the host.

`make verify-architecture` checks ownership and dependency constraints.
`make test-autocomplete` replays prompt formatting, acceptance, and host-context
behavior on synthetic inputs without starting inference or touching a live
application.
