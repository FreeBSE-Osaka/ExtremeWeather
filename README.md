# ExtremeWeather

ExtremeWeather is a working iOS prototype for official-first weather observation,
forecast-model comparison, satellite interpretation, and immersive 3D analysis.
It combines a native SwiftUI / RealityKit application with a Unity 6 + ArcGIS
weather-flight proof of concept.

This repository is the reproducible source submission for OpenAI Build Week.
Codex accelerated implementation, Swift/RealityKit and Unity iteration, simulator
debugging, and the process of turning a broad weather-observation concept into a
testable iOS prototype. GPT-5.6 helped structure source separation, uncertainty
language, quality checks, and the presentation narrative.

## What is included

- `ios/` — SwiftUI iOS application, XcodeGen specifications, RealityKit/ArcGIS views
- `UnityWeatherPoC/` — Unity source assets, shaders, cloud-flight controller, and project settings
- Historical/reconstructed weather demo data clearly separated from live observations
- No API keys, credentials, generated Xcode builds, Unity `Library`, or local caches

The Build Week historical satellite reference image is intentionally not redistributed.
The public build uses the included project-owned modeled cloud texture instead. The
production direction is to replace reconstructed inputs with current Himawari data.

## Requirements

- macOS on Apple silicon
- Xcode 16.4 or newer with iOS 17+ SDK
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.45 or newer
- Unity `6000.3.20f1` with iOS Build Support
- ArcGIS Maps SDK for Unity `2.3.0`
- Internet access for Swift Package Manager and public weather/map services

The iOS deployment target is iOS 17.0. Development was validated primarily for
iPhone 13 Pro / iOS 17.6.1 and the iOS Simulator.

## 1. Clone

```bash
git clone https://github.com/FreeBSE-Osaka/ExtremeWeather.git
cd ExtremeWeather
```

## 2. Install the ArcGIS Unity package

Download ArcGIS Maps SDK for Unity `2.3.0` from Esri's official download page:

https://developers.arcgis.com/unity/downloads/

Place the downloaded tarball at:

```text
UnityWeatherPoC/Packages/arcgis-maps-sdk-unity-2.3.0.tgz
```

The archive is about 498 MB and is deliberately excluded from Git. The Unity
package manifest already points to this relative path. No ArcGIS API key is stored
in this repository; the included scene uses services that can run without a
project-specific key, while key-protected services require the reviewer to provide
their own credential.

## 3. Generate and export the Unity scene

For a Simulator export:

```bash
UNITY_APP="/Applications/Unity/Hub/Editor/6000.3.20f1/Unity.app/Contents/MacOS/Unity"

"$UNITY_APP" \
  -batchmode -quit \
  -projectPath "$PWD/UnityWeatherPoC" \
  -executeMethod ExtremeWeather.UnityPoC.PoCBuilder.BuildIOSSimulator \
  -logFile -
```

For a physical iOS device export:

```bash
"$UNITY_APP" \
  -batchmode -quit \
  -projectPath "$PWD/UnityWeatherPoC" \
  -executeMethod ExtremeWeather.UnityPoC.PoCBuilder.BuildIOS \
  -logFile -
```

These commands recreate the Unity scene and write generated Xcode projects to
`UnityWeatherPoC/Build/iOSSimulatorRecording` or `UnityWeatherPoC/Build/iOS`.

## 4. Generate the host Xcode project

Simulator:

```bash
cd ios
xcodegen generate --spec project.yml
open ExtremeWeather.xcodeproj
```

Physical device:

```bash
cd ios
xcodegen generate --spec project-device.yml
open ExtremeWeatherDevice.xcodeproj
```

For device deployment, select your own Apple Development team and bundle identifier
if Xcode requests signing changes. API-assisted analysis is optional; an OpenAI API
key can be entered at runtime and is stored in Keychain, never in source control.

## Data and safety boundaries

- Official observations and warnings are shown separately from model guidance.
- Reconstructed historical scenes are labeled as demonstrations, not live weather.
- AI interpretation is supplementary and is not presented as an official forecast.
- Missing or stale sources remain visible as unavailable/stale instead of being
  silently replaced with invented values.
- Always follow official meteorological agencies and emergency authorities for
  safety-critical decisions.

## Current prototype status

The native observation and 3D presentation paths are functional prototypes. The
Unity cloud-flight renderer demonstrates the intended route from regional-scale
observation toward volumetric cloud inspection, but it is still an active proof of
concept. Live-data replacement, mobile performance tuning, and fuller automated
quality validation remain ongoing work.

## Main technologies

Swift, SwiftUI, RealityKit, ArcGIS Maps SDK for Swift, Unity 6, URP, custom HLSL
shaders, ArcGIS Maps SDK for Unity, XcodeGen, OpenAI API, Codex, and GPT-5.6.
