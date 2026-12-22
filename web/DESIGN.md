---
name: Parlans (website)
description: The download site for Parlans, private transcription for the Mac, in flat yellow and ink.
colors:
  yellow: "#FFC928"
  ink: "#1D1A14"
  paper: "#FFF9EA"
  ground: "#1D1A14"
  ground-raised: "#26221A"
  ground-high: "#322D23"
  line: "#403A2E"
  line-strong: "#857B68"
  text: "#FFF9EA"
  text-soft: "#D2CAB8"
  text-faint: "#A59C88"
  voice-you: "oklch(66% 0.17 252)"
  voice-2: "oklch(74% 0.15 60)"
  voice-3: "oklch(75% 0.17 148)"
typography:
  display:
    fontFamily: "Instrument Sans, ui-sans-serif, system-ui, sans-serif"
    fontSize: "clamp(2.75rem, 4.4vw + 1rem, 5.5rem)"
    fontWeight: 600
    lineHeight: 1.02
    letterSpacing: "-0.035em"
  headline:
    fontFamily: "Instrument Sans, ui-sans-serif, system-ui, sans-serif"
    fontSize: "clamp(2rem, 2.6vw + 1rem, 3.5rem)"
    fontWeight: 600
    lineHeight: 1.1
    letterSpacing: "-0.03em"
  title:
    fontFamily: "Instrument Sans, ui-sans-serif, system-ui, sans-serif"
    fontSize: "1.375rem"
    fontWeight: 600
    lineHeight: 1.2
    letterSpacing: "-0.02em"
  lead:
    fontFamily: "Instrument Sans, ui-sans-serif, system-ui, sans-serif"
    fontSize: "clamp(1.125rem, 0.4vw + 1rem, 1.3125rem)"
    fontWeight: 400
    lineHeight: 1.5
  body:
    fontFamily: "Instrument Sans, ui-sans-serif, system-ui, sans-serif"
    fontSize: "1rem"
    fontWeight: 400
    lineHeight: 1.55
  label:
    fontFamily: "Instrument Sans, ui-sans-serif, system-ui, sans-serif"
    fontSize: "0.875rem"
    fontWeight: 500
    lineHeight: 1.43
  mono:
    fontFamily: "ui-monospace, SF Mono, Menlo, monospace"
    fontSize: "0.875rem"
    fontWeight: 400
rounded:
  sm: "0.45rem"
  lg: "0.75rem"
  xl: "1.05rem"
  window: "14px"
  2xl: "1.35rem"
  band: "28px"
  full: "9999px"
spacing:
  gutter-phone: "20px"
  gutter-tablet: "32px"
  gutter-desktop: "64px"
  stack-tight: "20px"
  block: "48px"
  column-gap: "64px"
  section-compact: "64px"
  section: "96px"
  container: "1360px"
components:
  button-primary:
    backgroundColor: "{colors.yellow}"
    textColor: "{colors.ink}"
    rounded: "{rounded.full}"
    padding: "0 24px"
    height: "48px"
    typography: "{typography.body}"
  button-outline:
    backgroundColor: "transparent"
    textColor: "{colors.text}"
    rounded: "{rounded.full}"
    padding: "0 16px"
    height: "44px"
    typography: "{typography.label}"
  button-outline-hover:
    backgroundColor: "{colors.ground-high}"
    textColor: "{colors.text}"
  nav-link:
    textColor: "{colors.text-soft}"
    typography: "{typography.label}"
    height: "44px"
  nav-link-current:
    textColor: "{colors.text}"
  panel-band:
    backgroundColor: "{colors.ground-raised}"
    rounded: "{rounded.band}"
    padding: "80px 24px"
  floating-capture:
    rounded: "{rounded.2xl}"
  hero-window:
    rounded: "{rounded.window}"
  code-block:
    backgroundColor: "{colors.ground}"
    textColor: "{colors.text}"
    rounded: "{rounded.xl}"
    padding: "20px"
    typography: "{typography.mono}"
---

# Design System: Parlans (website)

<!-- Scope: the website in web/ only (Astro + shadcn/Base UI + Tailwind v4). The macOS app's own UI is not described here. Rebranded from Bardo on 2026-12-22, from the Parlans brand kit. -->

## Overview

**Creative North Star: "Ink on Yellow"**

What is said becomes lines of text. The brand is a P written in five lines, one yellow and one ink, both flat. The home page opens on full yellow with ink type and one ink window where the live transcript runs; then the page is ink, the real app floats on it, and yellow returns once, for the privacy chapter. Everything else stays quiet.

**Key Characteristics:**
- Two surfaces, yellow and ink, set by `data-surface`; the same roles resolve inside each.
- Flat colour: no gradients, atmosphere or glow behind content.
- Instrument Sans everywhere; SemiBold and slightly tight for headings.
- Real app components, whole and legible, floating with `shadow-float`.
- Pill-shaped controls; hairline ledgers instead of cards.

## Colors

- **Yellow** `#FFC928`: the primary action on ink, focus on ink, selection, and the two yellow sections of the home page.
- **Ink** `#1D1A14`: the page, the text on yellow, and the primary action on yellow.
- **Paper** `#FFF9EA`: text on ink.
- **Speaker blue, orange and green**: speakers only, always on ink.

| Role | On ink | On yellow |
|---|---|---|
| `text` | `#FFF9EA`, 16.5:1 | `#1D1A14`, 11.3:1 |
| `text-soft` | `#D2CAB8`, 10.6:1 | `#332C18`, 9.0:1 |
| `text-faint` | `#A59C88`, 6.4:1 | `#4A3F1C`, 6.8:1 |
| `line-strong` (control borders) | `#857B68`, 4.2:1 | `#6E5C1C`, 4.3:1 |

### Named Rules
**The Yellow Is Never Text on Light Rule.** Yellow on white or paper is 1.5:1. There it is a fill with ink on top, never text or an icon.

**The Action Contrasts Rule.** The primary action is yellow with ink text and icon. On a yellow surface it flips to ink with paper text, as in the brand kit.

**The Two Yellows Rule.** At most two yellow sections per page, never touching. Secondary pages are ink from top to bottom.

**No violet and no bard.** Both belong to Bardo, a different product.

## Typography

**One family:** Instrument Sans variable (400 to 700), self-hosted from the brand kit with its OFL license in `src/assets/fonts`. `ui-monospace` for commands and paths.

- **Display** (600, clamp 2.75rem to 5.5rem, 1.02, -0.035em): the one `h1` per page and the privacy heading, 11 to 14ch.
- **Headline** (600, clamp 2rem to 3.5rem, 1.1, -0.03em): section `h2`, versions and step numerals, 14 to 18ch.
- **Title** (600, 1.375rem, 1.2, -0.02em): ledger rows, steps, privacy terms.
- **Lead** (400, clamp 1.125rem to 1.3125rem, 1.5): the one sentence under a heading, 30 to 52ch.
- **Body** 1rem, **Label** 0.875rem at 500 to 600, sentence case.

**The Short Measure Rule.** Headings and leads are capped in `ch`, so every section reads as one idea.

**The Numbers Align Rule.** Sizes, versions and step numerals use `tabular-nums`.

## Layout

- **Container:** one `shell` utility: full width, capped at 1360px, centred, with a gutter of 64px (desktop), 32px (at or below 64rem), 20px (at or below 40rem). Nothing else defines page width.
- **Grid:** two-column splits on `minmax(0, 4fr) minmax(0, 7fr)` (text : picture), mirrored to 7:4 with `flip`; the hero splits in halves; the download page's first-run block 6:5. Column gap 64px; collapses to one column below `lg` with 40px gap.
- **Section rhythm:** 96px vertical padding per section on desktop, 64px below `lg`; a heading block sits 48px above its content; heading to lead 20px; footer starts 128px (96px below `lg`) after the last section.
- **Hero:** fills the first viewport (`100dvh` minus the nav) on desktop, with waveform and transcript beside the heading. On phones its columns stack inside the same 20px shell gutter.
- **Ledgers:** facts, models, steps, versions and privacy terms are lists ruled by a top border on the list and a bottom border on each row, with a right-aligned tabular value where there is one. Three-up ledgers separate columns with vertical hairlines.
- **Responsive captures:** mobile uses complete, proportionally resized WebP sources at max-width 40rem. Never use a source cropped through a sentence or control. Main images fill the inner shell width; maintain its 20px phone gutter. The participants sheet (max 517px) and the search stack (max 320px) show at their real size, centred in their panels.
- **Hit targets:** nav and footer links are at least 44px / 40px tall.

## Elevation & Depth

One shadow, **Float** (`0 24px 48px -12px oklch(0% 0 0 / 0.55), 0 2px 6px oklch(0% 0 0 / 0.35)`), for app pictures, the hero's ink window and the phone menu. Sections, panels, ledgers, the navigation and the footer are flat.

## Shapes

Pills for every control. App captures use `rounded-capture` (12px, 4px on phones). The hero window uses `rounded-2xl`, the panels 28px. Radii derive from `--radius: 0.75rem`.

## Components

### Brand
Files come from the brand kit, unchanged, in `public/assets/marca`. Never rebuild the logo, retype the name beside the symbol, or use the P as the initial of the name.
- `parlans-horizontal-oscuro.svg`: navigation (109px wide; the kit's minimum is 100px) and footer (141px).
- `parlans-vertical-oscuro.svg`: the close of the home page (160px tall, 144px on phones).
- `parlans-icono.svg`: Descargar and the closing panels, where the name is already read.

### Buttons
| State | Primary on ink | Primary on yellow | Outline on ink |
|---|---|---|---|
| Rest | ink on `#FFC928`, 11.3:1 | paper on `#1D1A14`, 16.5:1 | paper on ink, 16.5:1 |
| Hover | on `#FFD85C`, 12.6:1 | on `#3A3428`, 11.8:1 | on `#322D23`, 13.0:1 |
| Pressed | on `#F2BA12`, 9.8:1 | on `#0F0D09`, 18.5:1 | same, 1px down |
| Focus | 2px yellow ring, 11.3:1 | 2px ink ring, 11.3:1 | 2px yellow ring |
| Disabled | `#A59C88` on `#322D23`, 5.0:1 | `#4A3F1C` on `#F2BA12`, 5.9:1 | as primary |

States use solid colours, never opacity, so the ratios hold on any surface. 48px tall (44px small), 20px leading icon.

### Download CTA
The primary button for the visitor's computer, then a faint line with requirements and version, then "Otras descargas". Versions and links come from the newest GitHub releases when the site builds (`src/lib/site.ts`, `src/lib/releases.ts`), whether their files start with `Parlans-` or `Bardo-`. While the offered release is a Bardo one, the line adds "todavía con el nombre Bardo" and Descargar explains it; steps name the app the visitor will see. Both disappear with the first Parlans release. On phones the button shares or copies the link.

### Live Waveform (signature)
The hero's picture is the app's live recording waveform with the Streaming Conversation under it, inside one ink window on the yellow (speaker colours do not read on yellow), drawn by the rules in `LiveRecorderView.swift` from generated levels: the Mac's audio rises above one shared line coloured by whoever speaks in the conversation under it (Valentina orange, Diego green; Tú is the blue microphone below), with the odd brief aside over the speaker and silence between passages, the microphone falls below it in blue (2px bars every 4px, height = level², a 3px gap each side of the line), older audio fades over the leading 35% into the page, the centre line is one gradient that eases toward the loudest voice's colour and back to the grey hairline in silence, and a thin red playhead fading at both ends marks where audio enters. It runs continuously, stops off screen and while hidden, and stays still under Reduce Motion.

### Streaming Conversation
Under the hero waveform: an invented meeting about the app (who is taking notes, nothing leaves the Mac, each voice gets a name, moments, search, skipped silences), looping. Centred, 17-21px medium text with 14px soft speaker labels and dots, three or four passages visible, older ones dimming into a top mask. Each passage takes its full space at once and the column glides once (700ms, `cubic-bezier(0.22, 1, 0.36, 1)`); its words then resolve through opacity (350ms each, 95ms apart, longer breaths after sentences). Stops off screen and while the tab is hidden; still under Reduce Motion.

### Ledger Lists
The house pattern for facts: ruled rows, a bold title on the left, a faint note beneath, an optional right-aligned tabular value. Used for transcription choices, download sizes, install steps, privacy terms and release notes.

On Descargar, "Elige tu equipo" is a ledger of the computers Bardo runs on (Mac, Windows, Windows en ARM): requirement note, file name in faint mono, and a 44px outline "Descargar" pill on the right (full width on phones), or "Pronto" in faint text while a platform has no release. The visitor's own row carries "Este equipo" in soft text. Download sizes gain Mac and Windows value columns (7rem and 6rem, headed in faint text) once Windows ships.

### Speaker Legend
A row of 10px round dots in the speaker hues followed by the speaker's name in soft 14px text, placed beside the capture it describes.

### Navigation
An opaque ink pill, sticky, 56px tall, capped at 60rem, with a hairline border. It is opaque because its text must read over yellow and ink. The home hero runs under it (`-mt-17 pt-17`). The strip above it and the browser's `theme-color` follow the section below (`src/scripts/edge-surface.ts`). Pulling past the top shows the same colour as the top of the page; past the bottom, the footer's (`src/scripts/canvas-edge.ts`).

### Page structure (home)
1. **Escribe**: yellow hero, then live transcription and reading on ink.
2. **Vuelve a cualquier conversación**: a bento of three tiles with one radius (28px, 21.6px on phones) and one gap (24px, 16px on phones): the player across the top without text (on phones with a 10px margin in the capture's own grey, so the corners never cut its window buttons), then two panels on ground-3, each with its text and its picture (participants, search). Captures never overlap: they share one dark and blur together.
3. **Nada sale de tu Mac**: yellow, three facts.
4. **También en Windows**: text and download on the left, the reading pane on the right.
5. Close: vertical logo, one line, the download.

### Motion
The hero waveform and conversation are the authored motion; both stop off screen and stay still under Reduce Motion. The rest is a 200ms state transition and a single reveal.

## Do's and Don'ts

- **Do** show only captures without the old name or icon.
- **Do** take every page width from `shell` and every gutter from `--gutter`.
- **Don't** put speaker colours directly on yellow.
- **Don't** set the logo with a shadow, a tilt or another colour.
- **Don't** crop captures through sentences or buttons.

### Phone composition refinements
Keep all app captures inside the shell padding and preserve their natural aspect ratio. At widths below 40rem, every app capture except the bento's player uses the same 4px radius so corners remain consistent without hiding toolbar controls. Use 24px vertical padding for regular sections (48px between adjacent content blocks), 24px between text and image, and 32px before feature lists. The yellow privacy chapter keeps 48px inner padding. Do not make every screenshot the same width: secondary sheets and search sit inside their panels, up to the real sizes above.

On phones, do not reserve classic scrollbar tracks: `scrollbar-width: none` and the WebKit scrollbar fallback let section backgrounds span the full viewport. Keep the internal 20px shell padding on both sides of text and captures. Vertical scrolling remains native. Phone navigation now uses the normal shell gutter, the horizontal logo at 34px and an icon-only native navigation disclosure; do not squeeze the desktop link row onto a phone. Use the Apple-style square-and-up-arrow share icon.


### Mobile navigation and hero
Below 40rem, navigation keeps a 44px brand target and a 44px icon-only summary labelled “Navegación” for assistive technology. Its native details disclosure contains 48px links to Novedades, Privacidad and Descargar; Escape returns focus to the summary, clicking outside closes it, and navigation closes it. The desktop link row remains available from 40rem upward. Keep the dropdown inside the viewport without adding a framework or animation dependency.

The phone hero uses 32px top / 24px bottom padding, 20px between the heading, lead and CTA, and 24px before the demo. The lead is 16px with relaxed line height; the heading scales from 38 to 44px. The waveform is 112px tall and the transcript viewport 144px so the demonstration supports the first screen without dominating it.

The live-transcription picture is the real window, cut below the last complete line (`03-transcribiendo-en-vivo.webp`); phones get its transcript pane (`transcripcion-en-vivo-panel-960.webp`).


### Navigation disclosure motion
The mobile trigger is a 44px icon-only control, retaining an accessible navigation label and expanded state. Enhance the native details with `t-dropdown` from transitions.dev: top-right origin, 250ms opacity/scale open, 150ms close. Keep details open while the closing transition runs, make closing content inert, cancel stale timers/frames when reopening, and restore summary focus with Escape. Reduce Motion skips the transition and delays. The native disclosure remains usable without JavaScript because motion classes are installed only during enhancement.
