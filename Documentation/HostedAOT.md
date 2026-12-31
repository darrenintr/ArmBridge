# Testing AOT compatibility for hosted apps

ArmBridge automatically warms the main executable of an eligible ordinary ARM app
in the background. On a later launch HAO can reuse the cache from
`~/Library/Caches/ArmBridge/AOT`. HAO continues to validate the cache directory,
runtime build, CPU profile and signed ARM image before executing cached code.
The low-priority worker handles input and output files up to 128 MiB each,
allows up to 512 MiB in the cache directory, reserves 1 GiB of free disk space
and stops after 60 seconds.

Hosted Developer ID apps such as Gemini require library validation, so HAO reads
their AOT code from its root-owned system directories only. You can check whether
the installed runtime can produce a compatible cache for the exact installed guest
in a private scratch directory. This procedure runs the translator offline and
executes no app code.

Set `app` to the installed ArmBridge wrapper and `guest` to the original ARM
executable inside its `Contents/Resources/ArmBridgeOriginal` directory.

```bash
app='/absolute/path/to/installed/Example.app'
guest="$app/Contents/Resources/ArmBridgeOriginal/Example.app/Contents/MacOS/Example"
engine="$app/Contents/Helpers/hao"
scratch=$(mktemp -d /private/tmp/armbridge-hosted-aot.XXXXXXXX)
"$engine" --hosted-app --check-only -- "$guest"
"$engine" --aot --cache "$scratch" -- "$guest"
"$engine" --aot --check --cache "$scratch" -- "$guest"
```

The last command reports whether the scratch cache matches this runtime, this
CPU and the signed guest's code. Recheck after a guest or runtime update.
On Intel macOS 26.7.4 the installed Gemini build passed hosted preflight, but
its 337 MiB executable exceeded the full-image AOT emitter's capacity and
produced no cache.

Any system deployment needs a separate administrator-controlled build and
installation. HAO can generate into its existing system cache directory
`/private/var/db/hao` when it runs as root with the default `--aot` destination.
The administrator must independently verify and control the runtime and input.
A scratch result remains user-controlled and is for compatibility testing.
