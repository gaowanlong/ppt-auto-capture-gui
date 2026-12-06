# Signing material

Drop the four pieces of HarmonyOS signing material here and
`scripts/sign-ohos.sh` picks them up automatically:

| File | What it is |
|---|---|
| `*.p12` | keystore holding the private key that signs the package |
| `*.cer` | application certificate issued for that key |
| `*.p7b` | provisioning profile binding `bundleName` + certificate |
| passwords / alias | passed through `OHOS_STORE_PWD`, `OHOS_KEY_PWD`, `OHOS_KEY_ALIAS` |

Everything in this directory is git-ignored except this file. Never commit a
private key or a profile — a leaked `.p12` lets anyone sign packages as you.

Getting the material:

- **Fastest (debug, your machine only)**: DevEco Studio → sign in with a Huawei
  account → Project Structure → Signing Configs → *Automatically generate
  signature*. It writes the files to `~/.ohos/config/openharmony`, and the
  script finds them without copying anything here.
- **For sharing a package (release, any device)**: AppGallery Connect →
  your app → *Certificates, APP ID and Profile*. See
  [`docs/ohos-signing.md`](../../docs/ohos-signing.md) for the walkthrough.
