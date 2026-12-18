# An Ed25519 login proof, signed in the caller's cell / through the vault

1.72 ms / 1.67 ms, medians of three boots of 50 calls (1.69–1.80 / 1.65–1.79
ms). The round trip alone, a `get` of an absent name, 0.10 ms. A vault `put`,
one commit, 9.2 ms.

- [Dec 2, the vault](../vault-signing.md)
