---
name: visual-check
description: Verify an iOS screen by looking at a real render and comparing it with a reference (Figma, screenshot or design-system.md). Use after UI changes or when the user sends a screenshot.
---

# Visual check

A UI change is verified only after you have looked at a rendered image of it. Code reading, a green build and an accessibility tree are not visual proof. If you could not look, say "not visually verified".

## 1. Get the render (first route that works)

1. **Mac, Apple's Xcode plugin**: render the SwiftUI preview (`RenderPreview`) for a single view. Use the device interaction tools for a full flow.
2. **Mac, MobileBuildMCP**: `session_show_defaults`, then `build_run_sim`, `snapshot_ui`, `screenshot`.
3. **No Mac, pull request open**: if the repository has a `pr-check` workflow, it pushes images to the branch `pr-screens`. Run `git fetch origin pr-screens`, then `git show origin/pr-screens:pr-<number>/<file>.png > /tmp/<file>.png` and open the file. Check that `commit.txt` in the same folder matches the commit you are judging.
4. **Otherwise**: ask for one screenshot from the user's iPhone. Name the screen and state you need.

The simulator has no camera. Viewfinder, focus, haptics and on-device models need a real iPhone.

## 2. Get the reference

Use the Figma frame if Figma is connected, else the user's reference image, else `docs/design-system.md`. With no reference, review against the design system and say so.

## 3. Compare

Go through these in order and write down only differences:

- Layout: safe areas, alignment, spacing, clipping, overlap
- Type: font, size, weight, truncation
- Colour: token used, contrast, dark and light if the app supports both
- Symbols: name, weight, scale
- State: loading, empty, error, disabled
- Dynamic Type at an accessibility size, tap targets of at least 44 pt, VoiceOver labels
- Native behaviour: back swipe, sheets, scroll edges, Reduce Motion

## 4. Fix and repeat

Fix the largest difference first and render again. Stop after three rounds and report what remains.

## Report

One table: element, expected, seen, status (fixed or open). Then one line on which route produced the image.
