# Dive Max for macOS

Dive Max lets you type or speak an instruction, preview the proposed action, and inspect what changed. Its native SwiftUI workspace includes an interactive poster, a floating command bar, streaming model adapters and a separate AppKit benchmark. [中文](../README.md)

![The built-in canvas and inspector](studio.png)

## Build

Use Swift 6, a macOS 26 or newer SDK and Python 3. The deployment target is macOS 14. The tested machine was an Apple M1 on macOS 27.2. The build uses a local ad hoc signature and has no Apple notarization.

```sh
git clone https://github.com/violet4310/dive-max.git
cd dive-max
./Scripts/build.sh
open "dist/Dive Max.app"
```

Try a built-in command such as `点击「海岸」` in the poster workspace. This changes the scene to the coast without any API call. The interface and command examples are mainly in Chinese. To work with a real app, select the desktop tab, grant Accessibility to the relevant build and choose a test window. Start in preview. Enable Screen Recording only if you need window OCR or vision.

- Control–Option–D toggles the panel. Control–Option–V toggles speech. Control–Option–Period stops the current task.
- Plain instructions can run without a model. The cloud mode supports `SSY_API_KEY` or a key entered in the app. The configurable service accepts compatible Chat Completions requests. Other adapters and optional local models are documented in the [guide](../GUIDE.md).
- Preview can make paid requests. A cloud planner can receive the goal, visible control labels and recent actions. The built-in canvas can include an image. Sharing a desktop window, cloud audio or follow-up listening requires separate opt-in. Review actions carefully and avoid private or consequential windows. A stop cannot undo a completed action or recall submitted data.
- Clear desktop clicks can run immediately in execution mode. Model proposals, edits, visual choices and selected higher-impact actions require review. A proposed mark can be drawn without issuing a click. The system rechecks targets on each step.

## Reproduce the comparison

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
