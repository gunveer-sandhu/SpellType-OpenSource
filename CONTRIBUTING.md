# Working on a fork

Start with the [build instructions](README.md#build-and-run). Run the nearest
check when you change the app, and record the result in your fork.

| Change | Command |
| --- | --- |
| Module ownership or dependencies | `make verify-architecture` |
| App behavior and setup | `make test-app` |
| Prompts, context, suggestion lifetime, or acceptance | `make test-autocomplete` |
| Complete candidate | `make verify-all` |

For a host integration, describe the app and macOS versions, the writing
surface, and how you verified placement, dismissal, and accepted text. Use
synthetic drafts. Keep captured Accessibility trees and local logs on your
machine unless you have reviewed and redacted them for sharing.

Keep app-neutral autocomplete decisions in Autocomplete and app-specific reads,
placement, and text insertion in the surface adapters. Update the appropriate
fixtures or checks when changing a behavior those boundaries enforce.
