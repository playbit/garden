# 2026-12-02, M13 release qualification, Clicker by source hash

The [clean physical Mac acceptance](../sharing_plan.md#first-acceptance-test)
remains open. All three runs used the same signed, notarized and stapled
`Garden.zip`. The author changed `tests.clicker.ON` to magenta after packaging
and committed the edit on the author's Garden.

| Identifier | Value |
| --- | --- |
| Tested Garden revision (`ae11a82`) | `ae11a82437c99083d59730f0b42d543180fecfcc` |
| Final zip SHA-256 | `5b18f8c3989f8e357bf19198a74bf867e085b410045acaf5448ec41be79456e1` |
| Author's Garden commit | `60cde8e46f52b375aa8d4fc731c8158e1122e0e172803603fe87abfbaf47797c` |
| Post-package source hash of `tests.clicker.main` (base58) | `6VbQy3JZjFDsdsiFTQLz13XkA4L9uEx7RKKqbNH9zpj5` |

## Public AP on two physical development Macs

On **2026-12-01 Pacific**, the author ran macOS 27.2 and the recipient ran
27.0.1. Both Macs had developer tools. Finder opened the zip on the recipient.
Signed-out Home accepted the pasted hash and offered Add. The two distinct
ordinary accounts both reached “Sign-in service is unreachable.” An independent
QUIC handshake to `ap.garden.playbit.app:4433` offering the candidate's
`garden-ap/2` returned the following error before authentication.

```text
CRYPTO_ERROR 0x178 (remote): tls: no application protocol
```

The author could not serve the revision. Recipient status stayed
`absent 0 objects 0 bytes 0 us`. No recipient build ran.

## Clean macOS guest

In an arm64 macOS 27.2 guest (26B123) with a fresh profile and stock tools,
Safari downloaded the zip and Finder opened the quarantined app. Gatekeeper
accepted the notarized Developer ID. The guest reported `kern.hv_support=0`.
Garden stopped at VM startup with “Virtualization is not available on this
hardware.” The run ended before Home.

## Isolated relay on the two development Macs

Two disposable fixture accounts used the `TestGardenProfiles` relay from
`playbit/garden-ap` at `9ffc6213276bd0a9a554be3417458658e2fac4d3`. The
launcher supplied the test relay route and account port to the packaged
GardenVM. Home shared the edited revision and copied the hash above. On a
fresh starter disk the recipient pasted it, confirmed Add and signed in.

| Check | Recipient observation |
| --- | --- |
| Initial miss | `absent 0 objects 0 bytes 0 us`, with no binary for the hash |
| Verified transfer | 5 objects, 3,287 bytes in 3,728,140 µs |
| Local build | Bundled SDK produced a 75,860-byte binary, SHA-256 `6ef430ac7ecfc504a7e2869c5ff0b22ad5e4bb759897399d51e14b9720832055` |
| First play | Rectangle 10 turned magenta and showed `clicked: 10 at +0 ms`. Clicker exited 0. |
| Repeat Add | The same hash played again. Home listed one Clicker pin. The full `main` log matched the original head and history byte for byte. |

After the author and relay stopped, the recipient rebooted Garden on the same
disk with no virtual NIC. Home reopened the pin. Rectangle 10 turned magenta
and showed `clicked: 10 at +2530 ms`. Clicker exited 0. A further offline
replay confirmed the rendered pixel was sRGB `#FF00FF`. The recipient's
`main` still pointed to `d24509b5ed76dc538f6333dbddb7a337dc59e828f947f8037185a67b91f2ac8c`.

## Rerun the open acceptance

1. Verify the saved zip against the digest above. With the public AP accepting
   `garden-ap/2`, share the recorded revision in the author's Home and keep it online.
2. On a clean, supported physical Apple silicon Mac with a fresh profile, open
   the same downloaded zip in Finder. Record the initial miss and `main` head.
   Paste the hash in Home, confirm Add and sign in with a different ordinary account.
3. Record the nonzero verified transfer and cold local build. Click rectangle
   10 and check its color and label. Add again and verify one pin and the original
   `main` head. Disconnect the author, reboot the recipient Garden offline and replay the pin.
