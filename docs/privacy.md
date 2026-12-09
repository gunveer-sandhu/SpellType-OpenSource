# Privacy

SpellType runs inference on your Mac. Accessibility allows the app to read
the active supported writing surface and place or insert a suggestion there.
Input Monitoring allows the app to track typing, dismiss suggestions, and
handle acceptance.

The standalone app uses a local model folder and stores its own settings and
model files. It has no account or product analytics upload. A support report
is prepared locally for you to inspect and copy. Review reports and screenshots
before sharing them.

Debug diagnostics are off by default. To explicitly enable them for a local
reproduction, launch with `SPELLTYPE_ENABLE_LOCAL_DIAGNOSTICS=1`. Logs stay in
`~/Library/Logs/SpellType-Community`. Live captures can contain draft text or
surrounding context. Use synthetic inputs for captures you intend to share.
The automated replays use synthetic inputs and avoid the live Accessibility tree.
