# Dive Max for macOS

Dive Max lets you type or speak an instruction, preview the proposed action, and inspect what changed. Its native SwiftUI workspace includes a single-window live monitor, a practice canvas, a floating command bar, streaming model adapters and a separate AppKit benchmark. [中文](../README.md)

![The built-in canvas and inspector](studio.png)

## Build

In the unpacked 0.12 source directory, use Swift 6, a macOS 26 or newer SDK and Python 3. The deployment target is macOS 14. The tested machine was an Apple M1 on macOS 27.2. The build uses a local ad hoc signature and has no Apple notarization.

```sh
./Scripts/build.sh
open "dist/Dive Max.app"
```

Launch opens **桌面** in preview mode, with no target, microphone or window image sharing enabled. Choose **画布** to try a built-in command such as `点击「海岸」` in the poster workspace. This changes the scene to the coast without any API call. The interface and command examples are mainly in Chinese. To work with a real app, select the desktop tab, grant Accessibility to the relevant build and choose a test window. Start in preview. Enable Screen Recording only if you need window OCR or vision.

- Control–Option–D toggles the panel. Control–Option–V toggles speech. Control–Option–Period stops the current task.
- Under **模型 → 云端 API**, supply a Shengsuanyun key for this process, or inherit `SSY_API_KEY`. Under **语音**, allow microphone audio and click the microphone to start. Automatic routing uses Qwen for task planning and may ask Gemini to resolve a disagreement over switch states through the same gateway. A fixed model selection disables this extra route. Cloud inference may be billed during preview, speculative planning, retries or review. The app does not install or load model weights.
- One live Seed Realtime socket carries PCM16 input, changed images, captions and PCM16 output. The live service receives sound even while a task runs or the conversation is idle. Uploads use at most about two JPEGs per second, from the canvas or a single window that you explicitly share. This can miss a brief visual change. System audio is excluded.
- A severely shortened or split transcript pauses the task. Standalone assent cannot authorize an action. Enable **整句复核** under **语音** to also stream each utterance and up to 260 ms of preceding audio to Shengsuanyun Seed ASR 2.0 for a separate fee. Only a suspect final waits up to two additional seconds. A recovered command requires individual confirmation for desktop actions. This setting defaults to off.
- With **边听边规划**, one tentative plan can start per utterance. The optional **提前核对开关** adds at most one independent read for eligible switch groups. Neither can act before final transcription. A changed command cancels the previous draft. Already issued requests may incur charges. The extra read is off by default.
- A separate streaming planner proposes actions, and the native Swift executor checks the target and the result. A local speech onset or the first keystroke in the composer cancels pending work and clears the previous review. The audio tap invalidates pending actions after roughly 80 ms of voiced samples. A possible onset can briefly delay a click until quiet resumes. The reference frame is the latest one sent by the first voiced packet, subject to capture latency. Keyboard edits silence both pending audio queues. Stopping cannot undo completed actions or retract data already sent.
- Desktop requests can include control labels, state and recent task context even without images. Window images and microphone audio require opt-in. Keep sensitive content out of the selected window. Switches can be grouped for review. Avoid unattended operation.
- Ask “How far along are you?” to pause a running task and hear the executor's confirmed step count. With memory enabled say “Resume the previous task” within 30 seconds in the same window. This starts a new plan only when a short, standalone request was interrupted after verified selections or toggle changes that are still uniquely visible. It never restores old approvals or retries uncertain input.
- With indexing enabled, say “Mark this view” and then “Compare the bookmarked view with the current screen.” The bookmark holds a frame number. Both spoken requests use the latest frame sent by the time each utterance started. Typed requests use submission time. “Clear the bookmark” removes the reference. The original frame expires on schedule.
- Enable 按时间回看 to index up to 60 sent frames for 30 seconds in memory. The default buffer holds three. Try “What was on the screen 5 seconds ago?” or select a shared frame using 回看 in the desktop preview. A spoken time refers to speech onset. Frame times are local send times. The current window is checked again before any input. To compare two pictures say “Compare shared frames 4 and 2” or select the first one with 选为起点 and the second with 比较两张图. The button fills a draft. This separate read-only request uses just the question, both sent images, their order and relative times. Live sharing continues. A missing or expired reference cancels the comparison.
- Named, writable macOS sliders require an integer range, an integer target and confirmation. The app attempts one value change and reads it back. Native slider behavior has not been tested on a live desktop.
- To revert a verified group of ordinary switches within 30 seconds, say “Undo the last switch changes.” Each desktop action needs a new confirmation. Other changes, navigation and submissions are excluded.
- Same-window task summaries expire after 10 minutes. A running session can refer to recent pictures under the current sharing permission. For a scrolling task, one earlier image can summarize up to three prior viewports side by side. They expire after at most 30 seconds. Only the current view supplies action targets. Clear memory in settings to stop the session and remove local task context. The screen can still display the latest instruction or receipt.
- The current implementation has failed on multi-step reasoning and dynamic forms. The [new evaluation](Validation.md) includes those failures. No paired comparison on these workflows establishes an overall lead over another assistant.

For graphics with a native Accessibility press action, the agent can use current window images to identify a control. Each press needs a separate review. An optional setting under window sharing also allows a proposed click on a locally detected shape. This sends an extra thumbnail key derived from the same screenshot for an independent cloud check. Only explicitly reviewed targets are eligible. Avoid sensitive windows or irreversible actions. The setting turns off when window sharing is disabled. Historical captions and previously visited pictures help with comparisons. They cannot authorize a click. When a user changes their mind, input that already reached the target stays in effect.

The optional **自动 · 分歧时深入复核** setting requests a limited reasoning budget on selected text-only disagreements. It can increase latency and cost. Separate cloud readers check structured forms and switch changes. A local calculation can supply counts and ranks from previously observed rows. The figures still need a complete source and a correctly interpreted question.

[Validation and limitations](Validation.md) includes real cloud speech replays with simulated voices, third-party web tasks, multi-page decisions and reports based on the human-authored WikiTableQuestions test split. These trials have no paired end-to-end results for the three other assistants.

[A separate speech experiment](Validation.md#在真实数据上改口重新筛选) drew car and bike records after the build was frozen. Two of three tasks reached the right page state. One met every requirement. Another had an extra confirmation that was cancelled before dispatch. A third stopped when the independent checks disagreed. These tests used synthesized speech, the capture queue, live cloud connections and an isolated offscreen WebKit page. They did not use a physical microphone or the macOS desktop input path.

[Two further batches](Validation.md#换数据和改口方式后再测) exposed an incorrect success report in build 20 and a premature stop in build 22. On the last three tasks, with 18 new records, build 22 passed two. Median cancellation took 87 ms. On the two successes, the first new action was dispatched a median 4.169 seconds after the correction ended. In two development replays of the failed task, build 23 reached the correct page with the minimum number of clicks. The final reviewer still disagreed. Both remain strict failures.

[Two matched speech comparisons](Validation.md#两个构建使用同一段改口录音) used identical audio and starting pages within each pair. Builds 18 and 23 passed zero and one of four field observation tasks. On four new tasks using home sensor data, builds 25 and 27 passed two and zero. Restricting a reader to field names lost context. Build 28 restored the complete initial observation. On three known replays it reached the right page twice. Both passed the predeclared check at correction onset. The original score checks activity at the later callback and counted neither. The remaining replay missed one item. Build 29 can veto a set that contradicts an explicit total returned by the planner or reviewer. This last change has offline coverage only.

In a [separate timing experiment](Validation.md#画面更新与动作回执的分开计时) on a local WebSocket server, the median time from a simulated final transcript to the first changed picture fell from 398.2 ms to 47.3 ms across six pairs. Control feedback rose from 18.5 to 24.3 ms. These measurements compare builds 18 and 22 on a synthetic canvas. Real microphone, desktop and network latency remain unmeasured in this experiment.

**Use selected text from another app.** In Cloud API mode, stop the voice session, choose the destination, then select 引用文字. Pick a different source and review its static text or switch labels locally. Choose up to 32 lines or 2,400 characters, enter the request in the same sheet and submit. The selected lines and optional calculations are sent for this task only. The source is a snapshot and receives no actions. Preview and execution are separate requests. Execution requires confirmation at each step. The task does not share memory with other turns.

[Matched planner comparison](Comparison.md) runs the upstream Freefall and Opensky loops on the same question, rendered screen and cloud model as Dive Max. These are small, adapter-based experiments with no voice input or live Skydive run.


When a new utterance starts before the first transcript is final, build 30 retires the earlier item. If the service merges a long pause and the next phrase into one item, you may need to repeat the full request. A reply without a fresh audio stream identifier can remain text-only. See the [offline replay](Validation.md#上句未定稿时改口).

## Offline checks

```sh
./Scripts/check.sh
python3 -IB Benchmarks/audit-workflows.py
python3 -IB Scripts/agent-report.py
```

Open `dist/实时智能体验证.html` locally to explore twelve matched three-way batches (216 attempts), two [version comparisons](Comparison.md#版本与开源循环的新表对照) with 44 scored attempts, nine spoken correction tasks on public records, eight matched speech pairs and twelve local timing pairs. You can filter by joint success, and inspect the timing of each spoken correction. The report is in Chinese and makes no network requests.

The [two additional web batches](Comparison.md#表单与模拟收件箱) exposed a hit-testing issue with nested controls and a missing slider input. After fixing the test interface and drawing fresh instances, Dive Max and Opensky scored 6/6 each, Freefall 4/6. One Freefall request was rejected by the local broker. The four shared successes were all single-step tasks. Median completion time was 3.01 seconds for Dive Max, 2.66 for Opensky and 4.55 for Freefall.

In [four new sets of table and checklist tasks](Comparison.md#查两道问题并更新真实网页清单), each loop received two human-written questions and the same real, offline TodoMVC page. A strict pass requires the exact final state and only necessary clicks. Dive Max passed 6 out of 24 tasks, Freefall 11 and Opensky 13. The final page was correct on 6, 13 and 19 tasks respectively. These totals span multiple versions. In the fourth batch Dive Max stopped before acting on five tasks. The broker rejected six Freefall requests across three tasks. Only one task in each of the first three batches passed for all three loops. None did in the fourth. Timing ends when the shared broker receives the last click. This is a comparison of adapted loops, with no original Skydive run.

The guide covers [speech, barge-in and visual history](../GUIDE.md) using generated audio. The `--during` check begins a second utterance after the first action is verified, while the original task is still running. It tests cancellation, preserving the first change and applying the correction. Real cloud tests require credentials and can incur charges. See the [architecture](Realtime.md) for pinned code references and data paths.

## Reproduce the historical comparison

```sh
python3 -IB Benchmarks/test_score.py
python3 -IB Scripts/desktop-report.py
./Scripts/check.sh
./Scripts/replay-frames.sh
./Scripts/build-bench.sh
```

The first two commands work with Python 3.9+ and no credentials. They regenerate a self-contained report at `dist/原版同机对比.html` and a CSV of all 67 timed submissions. The remaining commands require macOS. Optional tests of external services may incur charges.

[Download the offline reports and CSV](https://github.com/violet4310/dive-max/releases/download/v0.11.0/dive-max-0.11.0-benchmarks.zip). The results below refer to [v0.11.0](https://github.com/violet4310/dive-max/tree/v0.11.0). Version 0.11.2 decodes large charts at reduced resolution when controls are large enough. A brief pause invalidates earlier pixels and approvals. A still-image request can retry once with a fresh capture. A live upload stops on interruption. The separate `replay-frames.sh` benchmark uses only synthetic pixel buffers.

In a [follow-up test](../Research/verification.md) on an isolated background window, the final code was faster in five of six pairs against the 0.11.0 capture path. Median time through the second chart check fell from 332.5 to 262 ms. This excludes interaction, review and model latency. In a separate [foreground test](../Benchmarks/README.md), a 0.11.2 candidate chose three correct buttons. Only two submissions had usable clocks. Skydive could not be relaunched for a new comparison.

One same-machine run used seven typed tasks in three layouts. Dive Max 0.11.0 completed 21 on its first attempt. Skydive completed 19 initially and recovered the remaining two within the same instructions. Median time from dispatching Return to the last correct button event was 861 ms versus 2,412 ms. Dive Max was faster in 17 pairs. Skydive had the better median on chart selection. Review time from 12 tool-operated confirmations is included.

The suite was known during development. The clients ran sequentially, and Dive Max was tuned before its final run. This is a small, non-blind test of typed actions on a synthetic window. It cannot establish a general advantage or predict speech latency, human approval delays or performance on new apps. [Method and all results](../Benchmarks/README.md) · [Public receipts](../Research/measurements/desktop)

Dive Max is an independent implementation. It is unaffiliated with OpenAI, Skydive and the other projects evaluated. [MIT License](../LICENSE) · [Third-party notices](../THIRD_PARTY.md)
