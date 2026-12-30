# How it's put together

## How an install works

1. **Sign.** `SignPipeline` works out the entitlements each bundle gets, applies what you asked for, repairs what would
   stop the app from opening, signs every bundle and checks the result.
2. **Serve.** iOS only installs over the web, so a small server on the iPhone serves the signed app at
   `http://127.0.0.1`, on a random port and path. Only that iPhone can reach it.
3. **Ask iOS.** iOS wants an HTTPS address for the manifest that names the app. A stateless Worker answers with one, and
   can only ever point an iPhone at itself (`server/manifest`).
4. **Confirm.** Every signed app gets a private URL scheme, which is how FastSign knows that it landed.

`InstallRun` drives the four. How Burrow signs is explained [over there](https://github.com/fastsign-dev/Burrow/blob/main/docs/how-it-works.md).

## Finding your way around

| Path | What |
|---|---|
| `FastSign/Sources/FastSign/Contract.swift` | The types the screens and the engine share, and the `SigningEngine` protocol |
| `FastSign/Sources/FastSign/Engine/` | Certificates, signing, installing, working out what went wrong. No SwiftUI |
| `FastSign/Sources/FastSign/Feed/` | The catalogue and sources |
| `FastSign/Sources/FastSign/Model/` | The app's state: Library, catalogue, the install under way |
| `FastSign/Sources/FastSign/Views/` | The screens. `Views/Design` has the colours, type and shared parts |
| `FastSign/Sources/FastSign/Debug/` | Debug builds only: any screen, in any state, with made-up data |
| `FastSign/Sources/Burrow/` | Burrow, a submodule of [its own repo](https://github.com/fastsign-dev/Burrow). Changes to it go there |
| `FastSign/Sources/ZSign/` | zsign with a C API. `PATCHES.md` lists what we changed |
| `FastSign/Vendor/openssl/` | OpenSSL's libcrypto for iOS, made by `scripts/build-openssl.sh` |
| `FastSign/Vendor/FilePickerFixer/` | A tweak that comes with FastSign, made by `scripts/build-tweaks.sh`. Its source is [over there](https://github.com/VoidyWay/FilePickerFixer) |
| `server/manifest/` | The manifest Worker |
| `tools/` | The tests |
| `docs/` | What isn't obvious from the code |

## Tests

    bin/test                 # everything, on Linux
    bin/test engine sources  # some of it

You need Swift 6.4, a C++ compiler, make, perl, curl, the zlib headers, and Python 3 with `cryptography`. The first run
downloads OpenSSL and builds it, so that one takes a while. The scripts also look for a `private` folder. That's where I
keep my own setup and the store, and everything works without it.

They compile the app's own files and need no iPhone and no certificate: the ones they sign with are made on the spot.
`node server/manifest/test.mjs` tests the Worker. `tools/corpus-check` signs real apps, and small ones built to break a
signer, and checks the result with code that shares nothing with either signer.

## On an iPhone

    bin/ship                 # build, sign, install over Wi-Fi, open
    bin/look                 # a screenshot, into build/shots
    bin/tap X Y              # and bin/drag X1 Y1 X2 Y2
    bin/dev ...              # any pymobiledevice3 command

These need [pymobiledevice3](https://github.com/doronz88/pymobiledevice3), a paired iPhone (`FS_UDID`), zsign, and a
folder with `cert.p12`, `cert.mobileprovision` and `password.txt` (`FASTSIGN_TEST_CERT`).

Debug builds open on any screen in any state: `-FSLens <name>` as a launch argument, with the names listed in `Debug/`.
