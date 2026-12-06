# HarmonyOS signing and distribution

A HarmonyOS package cannot be installed from a bare `assembleHap` output. The
system verifies a signature chain that only a Huawei developer account can
issue, so signing is the one step in this project that cannot be automated
away: no account, no installable package.

Everything after that step is scripted. Once the material exists,
`scripts/sign-ohos.sh` signs, verifies, optionally installs, and optionally
uploads the package to a GitHub release.

## What you need

Four pieces, all from a Huawei developer account:

| Piece | Role |
|---|---|
| keystore `.p12` | private key that signs the package |
| certificate `.cer` | proves the key belongs to your developer identity |
| profile `.p7b` | binds `bundleName` + certificate; a debug profile also lists device UDIDs |
| alias + passwords | unlock the keystore |

The bundle name in the profile must equal `bundleName` from
`ohos/AppScope/app.json5` (`com.example.pptcaptureohos` today). If they differ,
signing fails with a bundle mismatch.

## Debug vs release

This choice decides who can install the result.

| | Debug profile | Release profile |
|---|---|---|
| Binds device UDIDs | yes | no |
| Installs on your machine | yes | yes |
| Installs on someone else's machine | no | yes, with developer mode on |
| Good for | your own verification | sharing a downloadable build |
| Where it comes from | DevEco, one click | AppGallery Connect |

`unsigned` debug profiles embed a `debug-info.device-ids` list. The device
refuses to install a package whose UDID is not on that list, which is why a
debug build cannot be handed to another person. If the goal is "download and
try it", request a **release** certificate.

## Route A — DevEco auto signature (fastest, debug only)

1. Open `ohos/` in DevEco Studio.
2. Sign in with a Huawei developer account (the IDE links it to
   AppGallery Connect).
3. **Project Structure → Signing Configs → Automatically generate
   signature**. DevEco registers this machine's UDID, issues a debug
   certificate and profile, and stores them in `~/.ohos/config/openharmony`.
4. `bash scripts/sign-ohos.sh --install`

The script reads `~/.ohos/config` directly, so nothing has to be copied into
the repository. This is the quickest way to get a runnable package on your own
HarmonyOS PC.

## Route B — AppGallery Connect release certificate (shareable)

Do this once; the files stay valid for years.

1. In [AppGallery Connect](https://developer.huawei.com/consumer/en/service/josp/agc/index.html)
   create the app with bundle name `com.example.pptcaptureohos`. The profile
   cannot be generated before the app exists.
2. **Certificates, APP ID and Profile → Certificates** → create a
   *release* certificate. AGC asks for a CSR; generate the key and CSR first:

   ```bash
   # set JH to the Java runtime DevEco ships
   JH=/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home/bin
   "$JH/keytool" -genkeypair -alias pptcapture \
     -keyalg EC -groupname secp256r1 -keystore pptcapture.p12 \
     -storetype PKCS12 -storepass '<store-password>' \
     -keypass '<key-password>' -validity 3650 \
     -dname "C=CN, O=YourOrg, OU=Dev, CN=PPT Capture"
   "$JH/keytool" -certreq -alias pptcapture -keystore pptcapture.p12 \
     -storetype PKCS12 -storepass '<store-password>' -file pptcapture.csr
   ```

   Upload the `.csr`, download the issued `.cer`.
3. **Profile** → create a *release* profile, select the certificate above and
   the app, then download the `.p7b`.
4. Copy `pptcapture.p12`, `pptcapture.cer` and the `.p7b` into
   `ohos/signing/` (git-ignored) and run:

   ```bash
   OHOS_STORE_PWD='<store-password>' OHOS_KEY_PWD='<key-password>' \
     bash scripts/sign-ohos.sh
   ```

The script detects the alias and the signature algorithm from the keystore, so
RSA and ECC keys both work without extra flags.

## Signing, installing, publishing

```bash
bash scripts/build-ohos.sh          # Rust .so + unsigned HAP (+ signing when material exists)
bash scripts/sign-ohos.sh           # sign the newest HAP and verify it
bash scripts/sign-ohos.sh --install # sign, then hdc install onto the connected PC
bash scripts/sign-ohos.sh --publish v2.16.0   # attach the signed HAP to a GitHub release
bash scripts/sign-ohos.sh --verify-only some.hap  # check an existing package
```

`build-ohos.sh` calls the signing script automatically at the end when material
is present, so the normal loop is one command.

Installing on a HarmonyOS PC requires developer mode: **Settings → About →
tap the build number repeatedly** until developer options unlock, then connect
by USB and confirm `hdc list targets` shows the device.

## Why CI cannot sign

The HarmonyOS SDK is not publicly redistributable, so a hosted GitHub runner
cannot compile this module at all — the build and therefore the signature must
happen on a machine with DevEco installed. `--publish` exists to bridge that
gap: build locally, upload the signed package to the release, and let everyone
else download it.

## Common failures

| Message | Cause |
|---|---|
| `Cannot read a private key from ...` | wrong `OHOS_STORE_PWD`, or the `.p12` holds only CA certificates |
| `bundle name ... does not match` | profile `bundle-name` differs from `AppScope/app.json5` |
| `profile is not valid` | profile expired, or its certificate is not the one in `--appCertFile` |
| `install failed ... 9568289` | device UDID not in a debug profile, or signature chain untrusted |
| `no such file: entry-default-unsigned.hap` | `build-ohos.sh` has not run yet |

`verify-app` failing is always fatal: do not publish a package that does not
pass it.

## Security

`ohos/signing/` is git-ignored, and so are `*.p12`, `*.p7b` and `*.jks`
anywhere in the tree. Keep passwords out of `build-profile.json5`, out of
shell history where possible, and out of CI logs. A leaked keystore lets someone
sign packages as your developer identity.
