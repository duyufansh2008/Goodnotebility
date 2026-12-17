# Optional Apple-hosted Paddle OCR files

**Not provisioned or active in this tree.** Today, selecting Paddle OCR continues to use
the existing immutable upstream/mirror files and the verified local cache. Vision,
PencilKit, Google Digital Ink, Apple Foundation Models and X-ASR are separate facilities;
their downloads, system-managed models, provider settings and privacy rules do not change.
Nothing here sends notes, OCR text or account credentials to Apple or another model vendor.

## The contract for a future Apple-hosted build

1. With a developer team, add Apple's **Apple-Hosted, Managed** Background Download extension
   in Xcode. Name its product `OCRPackDownloader.appex` and use the app's bundle identifier
   with the suffix `.OCRPackDownloader`. Provision the app and extension for the shared
   `group.bar.miles.MilesWrite` group; the existing widget alone is not a downloader.
   Put `BAAppGroupID`, `BAHasManagedAssetPacks=YES` and `BAUsesAppleHosting=YES` in the
   app's Info.plist as Apple specifies. Set the custom `MWOCRTeamID` in both bundles to
   `$(DEVELOPMENT_TEAM)`. No signing identity, extension, hosting, or App Store record
   is created by this change.
2. Stage **exactly one** file per pack, at `search-v1/<filename>`. Use only the canonical
   byte counts and SHA-256 values in `SearchAsset.suite`; JSON files are the canonical
   JSON dictionaries, not upstream YAML. Build each pack with the **on-demand** download
   policy, **never essential or prefetch**. Its ID is `ocr-v1-` + the filename with periods
   replaced by hyphens (e.g. `ocr-v1-small-onnx`). Check redistribution rights and the
   final file list before uploading. Staging a pack that contains extra files is unsupported.
   Run the offline preflight before packaging:
   `python3 ios/ci/validate-ocr-pack.py /path/to/manifest.json /path/to/isolated-payload`.
   It checks the actual Apple manifest structure, the sole iOS/on-demand selector, no extra
   files/symlinks, and the payload's length and digest against the app's pins. It never
   downloads, packages or publishes anything. App code rejects any individual compressed pack
   larger than its pinned file plus 1 MiB.
3. Add `OCRPackCatalog.plist` as a resource of the **app**. Its root dictionary must contain
   `teamID` (your actual ten-character team ID) and `versions` (a dictionary from the exact
   pack IDs you shipped to their positive integer Apple pack versions). Never source this
   mapping from the network. Unsupported IDs invalidate the entire catalog. Partial release
   is supported: Apple is offered only if every **missing** file for this operation has a pin.
4. Only for the provisioned app configuration, using a matching iOS 26+ SDK, add the Swift
   compilation condition `MW_APPLE_HOSTED_OCR` and set the app Info.plist boolean
   `MWEnableManagedOCR=YES`. Do not enable these in ordinary development or sideloaded builds.
   When the feature has been requested but signing configuration, catalog, shared container,
   compile flag, or supported OS is missing, the Apple option is withheld. On a provisioned
   build, choose a source explicitly for missing files. One such choice covers only the
   current OCR model and image-recognition setting. Background indexing does not authorize
   an Apple transfer. Failure/cancellation does not try another provider behind the user's back.
5. In a separate authorized validation session, exercise the extension on a signed device
   with Apple's local testing tools and TestFlight: fresh install (no downloads), Vision
   only, incomplete catalog, selecting a source, partial caches, cancellation (including
   before first progress), low storage/power, interrupted/stale pack, mismatched digest,
   retry and offline relaunch. Confirm no unexpected automatic asset/update downloads.

## Storage and progress

The app checks its existing OCR cache first and requests one pack at a time for only the
missing files. It verifies the server metadata ID/version and compressed size, then streams
the exact file from a pack-scoped read-only descriptor into a single atomic staging slot
(up to 76,554,979 bytes with this catalog; no whole model is loaded in RAM). Digest, length,
cancellation and power checks precede installation. A rejected file never replaces an old
cache entry. The engine continues to open its original verified cache paths.

Apple controls pack unpacking, temporary space and transfer scheduling; the staging bound
is **not** a limit on total OS disk use. The app requests removal after each pack to avoid
retaining both Apple and engine copies or subscribing to future updates. If the process is
killed or the system refuses removal, an OS-managed copy can remain. Only six fixed pack
identities are supported; the app does not create a new ID for each retry. Native transfer
progress is compressed pack bytes, not the number of installed/uncompressed bytes.
No energy, storage or throughput improvement has been measured on hardware.

Apple: [Downloading Apple-hosted asset packs](https://developer.apple.com/documentation/backgroundassets/downloading-apple-hosted-asset-packs),
[AssetPackManager](https://developer.apple.com/documentation/backgroundassets/assetpackmanager),
[WWDC25: Discover Apple-Hosted Background Assets](https://developer.apple.com/videos/play/wwdc2025/325/).
