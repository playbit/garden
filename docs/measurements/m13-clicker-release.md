# 2026-12-02, M13 release qualification, Clicker by source hash

The [clean physical Mac acceptance](../sharing_plan.md#first-acceptance-test)
remains open. The first three runs used the same signed, notarized and stapled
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

## 2026-12-02, post-vault release on the public AP

| Identifier | Value |
| --- | --- |
| Garden revision at packaging | `686a9b115a445fea9598247bdef473c0d5c0e448` |
| Stapled `Garden.zip` | 31,973,891 bytes, SHA-256 `28b3c73f3c2eeee10ec7b0867aab28cc73cece0df4f7a364bd9d016dedc53fe7` |
| Author's Garden commit | `60bc7a91f50c843ad771b9dee6dd91f74db117ab172d7559e4a079f14aa169f7` |
| Published `tests.clicker.main` | `9WXqeg38b6WtQ1HPsBViCC5PTV7GnLSYB1kSUMGyqgGH` |

**Relay deployment.** The packaged client uses `ap.garden.playbit.app` for
DNS and SNI, UDP 4433, Amazon Root CA 3 and ALPN `garden-ap/2`. The public
listener at `35.81.97.199` accepted `garden-ap/1` and rejected v2. Its
systemd unit selected binary `718c1ac2b74911b78f14b58bc041c20c37fca94a098e5247a34a9e7f1ef32625`.
The operator installed AP revision `ec1a8c4` with the existing public TLS
configuration and ordinary `-playbit` admission. [Deployed AP revision](https://github.com/playbit/garden-ap/commit/ec1a8c4fa5c7a91601e784ac8c5d9be6def4fe4a)
The running binary's SHA-256 was `b88a2b79d13de4c95eadee641ff18e7087d5a8a6be552ccc22fda22159e34738`.
A fresh QUIC v1 handshake offering only `garden-ap/2` negotiated it, verified
the DNS name and validated the chain against the packaged root.

**Author.** Apple accepted the notarization submission. Strict code-signature,
staple and Gatekeeper checks passed on the app extracted from the final zip.
On macOS 27.2 the author changed the on-colour of rectangle 10 alone to cyan
(linear Display P3 `0x3C003C003C000000`) and committed the edit on Garden.
Share in packaged Home prompted for an ordinary account, signed in, and
displayed “Hash copied. Keep Garden online to serve this version.” The
macOS clipboard and the committed source graph agreed on the hash above.

**Clean macOS guest.** The disposable arm64 guest on mbm1 ran macOS 27.2
(26B123). Its first probe returned `kern.hv_support=0`. It had a fresh
profile and stock tools. Safari downloaded and expanded the exact zip,
verified by SHA-256. Finder opened the quarantined app through Gatekeeper.
After Open, Garden reported “Virtualization is not available on this
hardware.” The guest stopped before Home.

**Physical development Mac.** The supplemental public-AP run passed on
mbm1, an M1 Max running macOS 27.0 (26A428) with `kern.hv_support=1`,
Xcode, Command Line Tools and Homebrew. The default Garden profile was
absent before launch. Safari downloaded the same zip. The extracted app
retained Safari quarantine and passed strict signature, staple and
Gatekeeper assessment. After the recipient confirmed Open on the unlocked
desktop, packaged Home started signed out.

| Recipient check | Observation |
| --- | --- |
| Starting state | `main` was `7ae722cd6dec887d9b30c3ddfd1f9099c3f4099fa075be16112a34bcb61b3ebd`. The published hash reported `absent 0 objects 0 bytes 0 us`, and its binary was absent. |
| Add by hash | The recipient pasted the full published hash via Remote Desktop. Home displayed that hash and offered Cancel or Add. Confirming Add prompted for the second ordinary account and resumed the fetch after sign-in. |
| Verified public transfer | `installed 4 objects 3559 bytes 1376078 us` |
| Cold local build | The bundled SDK built a 76,212-byte `program.g.bin`, SHA-256 `5751d8b6785c7f13cf8cdc37944f2a8652628bd4086a1cb5bb3a99f7752a7254`. Garden started those 76,212 bytes under the published source hash. |
| First click | Rectangle 10 turned cyan. The scene showed `clicked: 10 at +0 ms`, and Clicker exited 0. |
| Repeat Add | Entering the same hash prompted to play the local version. It reopened, rectangle 10 responded again, and Home listed one Clicker pin. The full `main` history matched the starting history. |

**Offline replay.** After the author shut down, the recipient rebooted
the same Garden disk with the packaged VM runner and no virtual NIC.
The first explicit launch omitted the profile lock. Home listed the pin,
but its build service could not attach. For the successful boot, the
operator took the usual exclusive `garden.lock` record lock and retained
it across exec of the packaged runner. The vault unlocked with the
recipient's existing device secret.

Home reopened the sole pin under the published hash. Rectangle 10 showed
`clicked: 10 at +3250 ms`, and Clicker exited 0. A further offline replay
confirmed a rendered pixel inside the rectangle was sRGB `#00FFFF`.
Source status after reboot was `installed 0 objects 0 bytes 0 us`, and
the full `main` history still matched. Playbot kept running on the host.
The stock-tools physical Mac run remains open. [Garden PR #18](https://github.com/playbit/garden/pull/18)

## Rerun the open acceptance

1. Build the [post-cutover revision](https://github.com/playbit/garden/commit/cbd1e1f1f72dfbc49ec58e01c0322474e06ae0ab)
   or a descendant that uses `ap.playbit.garden` on UDP 443. Follow the
   [distribution procedure](../vzrun.md#9-gardenapp-by-itself) to sign,
   notarize and staple Garden.app. Record the source commit and the SHA-256
   of the **final stapled zip** with the run using
   `shasum -a 256 _build/release/Garden.zip`.
2. Use that exact zip on both Macs. After packaging, change Clicker's colour
   on the author's Garden, commit it, share `tests.clicker.main`, and record
   the new source hash. Keep the author online.
3. On a clean, supported physical Apple silicon Mac with a fresh profile,
   verify the downloaded zip against the recorded digest and open it in
   Finder. Record the initial miss and `main` head. Paste the new hash in
   Home, confirm Add and sign in with a different ordinary account.
4. Record the nonzero verified transfer and cold local build. Click rectangle
   10 and check its color and label. Add again and verify one pin and the original
   `main` head. Disconnect the author, reboot the recipient Garden offline and replay the pin.
