# Third-party notices

SpellType builds against the Swift packages pinned in [`Package.resolved`](Package.resolved). The licenses and notices in [`licenses/`](licenses/) come from those exact revisions. Swift Package Manager downloads the dependency source during setup.

| Package | Version | License and notices |
| --- | --- | --- |
| [EventSource](https://github.com/mattt/EventSource) | 1.4.1 | [MIT](licenses/eventsource/LICENSE.md) |
| [MLX Swift](https://github.com/ml-explore/mlx-swift) | 0.31.3 | [MIT](licenses/mlx-swift/LICENSE), [embedded components](licenses/mlx-swift/THIRD_PARTY.md) |
| [MLX Swift LM](https://github.com/ml-explore/mlx-swift-lm) | 2.31.3 | [MIT](licenses/mlx-swift-lm/LICENSE) |
| [Swift ASN.1](https://github.com/apple/swift-asn1) | 1.5.1 | [Apache 2.0](licenses/swift-asn1/LICENSE.txt), [notice](licenses/swift-asn1/NOTICE.txt) |
| [Swift Atomics](https://github.com/apple/swift-atomics) | 1.3.0 | [Apache 2.0 with Runtime Library Exception](licenses/swift-atomics/LICENSE.txt) |
| [Swift Collections](https://github.com/apple/swift-collections) | 1.4.0 | [Apache 2.0 with Runtime Library Exception](licenses/swift-collections/LICENSE.txt) |
| [Swift Crypto](https://github.com/apple/swift-crypto) | 4.2.0 | [Apache 2.0](licenses/swift-crypto/LICENSE.txt), [notice](licenses/swift-crypto/NOTICE.txt) |
| [Swift Hugging Face](https://github.com/huggingface/swift-huggingface) | 0.9.0 | [Apache 2.0](licenses/swift-huggingface/LICENSE) |
| [Swift Jinja](https://github.com/huggingface/swift-jinja) | 2.3.2 | [Apache 2.0](licenses/swift-jinja/LICENSE) |
| [SwiftNIO](https://github.com/apple/swift-nio) | 2.99.0 | [Apache 2.0](licenses/swift-nio/LICENSE.txt), [notice and embedded components](licenses/swift-nio/) |
| [Swift Numerics](https://github.com/apple/swift-numerics) | 1.1.1 | [Apache 2.0 with Runtime Library Exception](licenses/swift-numerics/LICENSE.txt) |
| [Swift System](https://github.com/apple/swift-system) | 1.6.4 | [Apache 2.0 with Runtime Library Exception](licenses/swift-system/LICENSE.txt) |
| [Swift Transformers](https://github.com/huggingface/swift-transformers) | 1.2.1 | [Apache 2.0](licenses/swift-transformers/LICENSE) |
| [yyjson](https://github.com/ibireme/yyjson) | 0.12.0 | [MIT](licenses/yyjson/LICENSE) |

MLX Swift pins [MLX](https://github.com/ml-explore/mlx/tree/ce45c52505c8158ea48d2a54e8caae05efd86bfe) and [MLX C](https://github.com/ml-explore/mlx-c/tree/0726ca922fc902c4c61ef9c27d94132be418e945) as submodules. Their MIT texts and the licenses for fmt, metal-cpp, and nlohmann JSON are in [`licenses/mlx-swift/`](licenses/mlx-swift/). The SwiftNIO directory includes the llhttp, uSHET, and WIDE Project notices. The macOS app resolves the `Crypto` product of Swift Crypto, which uses Apple CryptoKit on macOS.

If you distribute a compiled app, verify which components the build includes and ship their applicable licenses and notices with it. This inventory covers the software dependency graph. Model weights and tokenizer data have separate provenance and terms.
