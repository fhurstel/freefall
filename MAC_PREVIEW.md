# Freefall Mac preview

A separate Apple silicon build based on Freefall 0.3.0 and upstream commit `67d3757`. The preview uses its own bundle identifier, preferences, app history, Freefall keychain service, data directory and loopback port. The downloaded speech models and the signed-in Codex CLI are shared. Removing a downloaded model also removes it for the regular app. Do not run both apps at once because they can compete for keyboard shortcuts.

## First run

1. Quit the regular Freefall app. Launch **Freefall Preview**. Complete the setup and keep **Dry-run** selected for the first checks. macOS can ask separately for permissions for this local build.
2. In **Settings → Voice**, choose **Test microphone locally**. Say something, then choose **Finish test** or wait eight seconds. Verify the recognized words and source. The test never starts a task.
3. Hold the talk shortcut, say “Open Calculator,” then release. By default the preview submits once on release using your selected speech recognizer. Check the dry run without pressing **Send request**. To edit or discard a local transcript first, enable **Settings → Voice → Review push-to-talk requests before sending**. Saved preferences take priority.
4. Type **Make captions yellow on black**, then **Reset captions**. Both commands run locally. **Settings → General** has additional color, Dock and floating window controls.
5. Choose **ChatGPT plan** in Models and try **gpt-5.6-luna** if available. The preview has its own settings. Switching a model never changes the CLI configuration.
6. In **Settings → Privacy → Custom instructions**, enter “Use metric units” and save it. This sends your instructions with future plans and the next Live connection even when task memory is off. Check with a unit conversion. Use **Clear** in that section to remove them. End Live before editing. Avoid storing secrets.
7. If you use ChatGPT plan and already saved a Gemini key in regular Freefall, **Settings → Voice → Live** offers an optional Keychain lookup. It is off by default. With Google sharing approved and the standard Gemini endpoint selected, starting Live can ask macOS for access. The preview passes the key to the local engine it launches and stores no duplicate. A Gemini key saved in the preview takes priority. Switching off the option restarts the engine to release the key.
8. For an optional Live test, first check which provider and permissions are selected. Live requires an eligible provider and credentials. With a local-only speech setting selected, Freefall blocks Live. Live streams audio and screen content. **Mute** stops microphone capture while screen sharing continues. Type a follow-up on a provider that accepts text turns. Turn off Live to end the session. Use **Esc twice** to stop.

## Changes

- Push-to-talk review records locally and sends the approved text through the existing task and confirmation paths. The original pointer is kept for commands such as “click.” No raw audio is sent to the planner in review mode. The selected local model or Parakeet v3 handles recognition, with on-device Apple Speech as a backup. Review does not disable screen capture. Leave **Let the model see Freefall** off if the draft must stay out of screenshots.
- Voice detection accumulates 10 ms slices for speech onset. The continuous voice pipeline uses 20 ms frames and a 520 ms silence threshold. Push-to-talk review uses the onset check and retains the whole recording. Live providers keep their own voice detection.
- The simulated Calculator now requires a completed 2+2 operation. The optional planner comparison measures first-turn targeting and whether the planner asks before acting. It does not execute model commands. A question-shaped response is only a proxy for asking appropriately.
- OpenAI Realtime input captions follow speech IDs to prevent a late completion from replacing the newest caption. Empty stream updates cannot occupy an offset or trigger false divergence.
- The Mac interface adds Dock access, a floating command panel, Live microphone mute, typed Live follow-ups, caption color presets and custom instructions across apps. These are independent implementations inspired by [OpenAI’s public Skydive description](https://openai.com/index/meet-skydive/) and [usage guide](https://learn.chatgpt.com/docs/features/skydive). The existing Guide, drawing, memory, app notes and control modes remain available. Use Background mode with the pinned panel to continue typing while Freefall works in a different app. Drive mode can move focus away from the panel. ChatGPT's internal model speeds, account integrations and service-side optimizations are outside this build.

## Verification and rebuild

Use a development environment as described in CONTRIBUTING.md. Run these commands from the repository root.

```sh
swift test --package-path app
PYTHONPATH=src python -m pytest tests/test_mac_review.py tests/bench/everyday_requests
PYTHONPATH=src python -m pytest
scripts/build_mac_preview.sh
```

The build script expects an installed Freefall 0.3.0 at /Applications/Freefall.app. It reuses its Python runtime and dependencies, installs the committed Freefall sources into a separate bundle and signs that bundle locally. The app is ad hoc signed and has no Apple notarization. The script refuses to replace an existing destination. Preview updates from the official release channel are disabled.

The following optional command uses real ChatGPT plan usage. It submits generated images of two mock windows, runs four cases three times per model and prints JSON summaries. No real screenshots, saved history or recorded speech are included.

```sh
PYTHONPATH=src python scripts/bench_mac_plans.py --use-plan --models gpt-5.6-luna gpt-5.6-sol --runs 3
```

## Live playback and screen checks

For local speech, the preview prefers Ava Premium when installed and otherwise uses the system voice. To download Ava, open **System Settings → Accessibility → Read & Speak**, open the information button beside **System voice**, then find **Ava (Premium)** under English (US). Relaunch the preview. If you already chose a voice, your selection stays in place. To change it, enable **Speak replies** and choose Ava under **Settings → Voice**. The voice download stays on your Mac.

The preview defaults to **Settings → Voice → Live → Speak Live replies on this Mac**. Gemini generates the answer. The Mac reads each completed transcript once instead of streaming the provider audio through the speakers. This adds a pause before speech. Microphone input is replaced with silence while a local reply plays and for 250 ms afterward. Press Esc or **Stop voice** to interrupt. To talk over replies, turn off the local option before starting Live and use headphones. Local playback does not change Gemini's processing or charges.

The command panel reports the first real screen frame received from the current session. **Settings → Privacy → Reconnect and check screen** restarts the connection after permission changes. Stop Live and finish any current task first. A check mark on a previous local build may remain in macOS even if the new build cannot capture. Authorize the current preview for both Screen & System Audio Recording and Device Control and Data Access. The latter lets Freefall mask password fields. Relaunch after changing permissions.

For an optional diagnostic, run the bundled executable with `--test-live-audio` after opting into the regular Freefall Gemini key with ChatGPT plan selected and approving Google. This makes two billable Gemini Live calls using a fixed sample sentence. It compares silence with artificial speaker feedback. It never opens a microphone, shares a screen, enables desktop tools or prints the key.

## Dictation in Drive

With the full screen shared and Live off, hold the talk shortcut and release after each request. These examples use a direct Mac action through the normal safety checks without waiting for a planner response.

- “Open a new tab” opens the default browser and checks for another tab.
- “Open a new tab and search for the weather in Seattle” opens a Google search in the default browser. The query goes to Google. The preview checks for a new tab, the search URL and the page title. It does not read a forecast aloud.
- “Open System Settings and find Wi-Fi” opens the pane and looks for its Wi-Fi control. “Circle my Wi-Fi network” highlights the current network name. “Circle my Wi-Fi MAC address” opens the current network's Details sheet and highlights the Wi-Fi address shown there. This can be a private address. No network setting is changed.

These checks depend on the app's accessibility controls. If a tab cannot be verified, check the browser before repeating the request. If Settings has a dialog open, finish or cancel that dialog first. If screen updates stop, use **Settings → Privacy → Reconnect and check screen**. Other requests can still take multiple planner turns.

### Connected Wi-Fi address and Live

In Drive, say “Open up System Settings, find the Wi-Fi I’m connected to and circle my MAC address.” The preview opens the connected network's Details sheet and circles the value beside **Wi-Fi address**. It does not change the private address setting. Close the sheet with **Cancel** before repeating this test.

Live can request these same verified actions through the Mac navigation tool when the whole screen is shared in Drive. The Mac checks the result before replying to Live. A second navigation attempt in the same reply is blocked. If the local screen checker cannot tell whether an action worked, it reports uncertainty. For private details, leave Live off because Live shares screen frames with its provider.
