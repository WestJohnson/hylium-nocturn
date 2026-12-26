---
name: Hylium Nocturn — Nocturne · Blood
colors:
  primary: "#FF8499"
  on-primary: "#100D12"
  surface: "#100D12"
  on-surface: "#F9EFF2"
  rail: "#0D0A0E"
  on-rail: "#F9EFF2"
  panel: "#1D171E"
  on-panel: "#F9EFF2"
  muted: "#C4B3BE"
  line: "#40313D"
  ring: "#FFC1CA"
  working: "#8EE0CA"
  warning: "#EBDD9C"
  error: "#FF7792"
  stale: "#C7A0DA"
  chart-1: "#F96280"
  chart-2: "#8EE0CA"
typography:
  title: {fontFamily: New York, fontSize: 26px, fontWeight: 600}
  body: {fontFamily: SF Pro, fontSize: 13px, fontWeight: 400}
  metadata: {fontFamily: SF Mono, fontSize: 11px, fontWeight: 400}
spacing: {xs: 4px, sm: 8px, md: 12px, lg: 16px, xl: 24px}
rounded: {sm: 4px, md: 6px, lg: 10px}
components:
  rail: {backgroundColor: "{colors.rail}", textColor: "{colors.on-rail}"}
  panel: {backgroundColor: "{colors.panel}", textColor: "{colors.on-panel}"}
  active: {textColor: "{colors.primary}"}
---
## Overview
A macOS agent monitor. The first read is which agents are working and on what. Macro-inspired density, neutral dark surfaces, quiet typography. The Blood edition supersedes the SwiftUI palette; no orange or brown tint.

## Signature Element
Hylium Nocturn angular winged H with ivory blades and a garnet center in the sidebar and Dock. Use the same vector geometry in both. One divided summary strip; active sessions have a thin mint gutter. No idle animation or pulsing highlights.

## Appearance and actions

Nocturne (0) is the default. Preserve Moonlight (3). Aurora adds cool sea-glass light over graphite; Nebula uses periwinkle contours on night ink. Only the top 316pt need accent lighting. Theme selection lives only in Hylium Nocturn → Settings… (⌘,); store the choice locally. Do not rasterize a window-size backdrop or run an ambient timer. Palette-dependent text and symbol caches must include the theme.

The menu bar uses a monochrome template silhouette rather than the Dock artwork. Show a time-stamped, label-free snapshot on demand and deep links to the workspace. Hidden windows must not keep monitors running. Keep remote agents in a separate view so a local process cannot be billed twice. Distinguish last known data from a current connection.

## Colors
Obsidian and oxblood. Garnet selection, spectral mint for active, pale gold for blocked, hot pink for errors and mauve for stale. Ruby bars against black plum tracks; height carries value, tooltips show counts. Aim for 4.5:1 text and 3:1 mark contrast. Native controls use system focus.

## Typography
New York serif display and SF Pro body, monospaced tabular data, system fallbacks. 26pt title, 30pt metrics, 13pt body, 11–12pt metadata. Long text truncates in the table and gets more room in the inspector.

## Layout
208pt sidebar; independent bot and session scrolling. Summary then workload table. 410pt inspector. Validate 1020×650 and 1250×790. Flat panels, fine rules, 4/6/10pt corners.

## Components
Overview, sessions, attention, usage, inspector, search and native filter menus. Include masked, empty, partial, offline and paused states. No data is a dash; zero remains a number. Pair state color with an icon and text. Large targets, native keyboard shortcuts. VoiceOver coverage for custom drawing remains separate.

## Research Log
OMH local dashboard palette, font and UX references. The reference is a direction, not a supplied screenshot. Preserve low-overhead rendering: static colors, no blur or continuous animation. A brief clock drives Blood easing for the mark, rail selection, workload rows, inspector, charts and quota gauges. Respect Reduce Motion, Low Power Mode, pause and window visibility.
## Nocturne · Blood moon
Make the first read recognizably Hylium Nocturn, gothic rather than kitsch. The supplied crystal is a rejection: remove it, no replacement in the header. 208pt rail with a winged ivory H, negative-space fangs and a garnet drop, serif Hylium Nocturn logotype over “written in blood”. Obsidian, faint upper-right eclipsed blood moon and engraved motifs, no distracting texture through rows. Carry the visual identity through Dock, menu mark, usage card, popovers, settings and stats. Prefer legibility over ornament. Only Settings offers themes. Keep the menu's five actionable rows, independent readings, unknown vs 0, paused and stale. UI work budgets: 2 ms warm menu, 8.33 ms full overview offscreen; test both sizes, hover/focus, keyboard, and no polling in background.