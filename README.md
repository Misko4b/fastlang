# FastLang

Zero-lag, zero-animation, anti-rollback keyboard layout switcher for macOS, written in Rust + native Carbon/Cocoa.

[English](#english) · [Русский](#русский)

---

## English

### What it fixes
- **Zero lag & zero center-screen HUD popup:** caches Carbon `TISInputSourceRef` handles in memory and switches directly via `TISSelectInputSource` (~1–2 ms) instead of triggering macOS's slow 350–500 ms `Fn` / `Ctrl+Space` popover animation.
- **Fixes the macOS non-Latin rollback bug:** actively verifies the active layout right after switching and flushes stuck TSM contexts so non-ASCII layouts (Russian, Ukrainian, CJK, etc.) stop silently snapping back to English on the first keystroke.
- **4 clean hotkey presets** *(selectable in menu bar)*:
  - `Ctrl + Space` — instant toggle (swallows macOS popup HUD)
  - `Left ⌘ → EN · Right ⌘ → RU` — dedicated 1-tap keys (zero conflict with `⌘C`, `⌘V`, `⌘Tab`)
  - `⌥ + Shift` — Windows-style tap toggle
  - `Caps Lock` — instant toggle (`Shift + Caps Lock` keeps real CAPS LOCK)
- **Minimal & private:** live 2-letter `EN`/`RU` menu bar badge, 0 external Rust crates, 0 network frameworks (`otool -L`), **no Screen Recording permission required**, ~417 KB binary, 0% idle CPU.

### Install (macOS 14+, Apple Silicon & Intel)
Requires Xcode Command Line Tools (`xcode-select --install`) and [Rust 1.85+](https://rustup.rs/).

```bash
git clone https://github.com/Misko4b/fastlang.git
cd fastlang
./scripts/install.sh
```

**First-run permission:**
- **System Settings → Privacy & Security → Accessibility** → enable **FastLang** *(auto-activates within 1–3 seconds; no Screen Recording permission needed)*.

**Uninstall:** `./scripts/uninstall.sh`

---

## Русский

### Что решает
- **Ноль задержки и никакой анимации посередине экрана:** кэширует `TISInputSourceRef` в памяти и переключает раскладку напрямую через `TISSelectInputSource` (~1–2 мс), полностью обходя тормозную анимацию `Fn` и `Ctrl+Space`.
- **Лечит баг macOS с откатом языка назад:** после переключения проверяет реальную раскладку и при откате macOS (в Chrome / Electron / Telegram / Spotlight) мгновенно дожимает нужный язык со сбросом зависшего TSM-контекста.
- **4 варианта переключения** *(выбираются в меню-баре)*:
  - `Ctrl + Space` — мгновенное переключение без системного попапа
  - `Левый ⌘ → EN · Правый ⌘ → RU` — отдельные клавиши по короткому тапу (`⌘C`, `⌘V`, `⌘Tab` работают как обычно)
  - `⌥ + Shift` — как на Windows
  - `Caps Lock` — мгновенная смена языка (`Shift + Caps Lock` — обычный CAPS LOCK)
- **Минимум нагрузки и 0 телеметрии:** аккуратный индикатор `EN`/`RU` в меню-баре, 0 сторонних крейтов, 0 сетевых фреймворков (`otool -L`), **не требует Запись экрана**, бинарник ~417 КБ, 0% CPU в простое.

### Установка (macOS 14+, Apple Silicon и Intel)
Нужны Xcode Command Line Tools (`xcode-select --install`) и [Rust 1.85+](https://rustup.rs/).

```bash
git clone https://github.com/Misko4b/fastlang.git
cd fastlang
./scripts/install.sh
```

**Разрешение при первом запуске:**
- **Системные настройки → Конфиденциальность и безопасность → Универсальный доступ (Accessibility)** → включить **FastLang** *(перехват подхватится сам за 1–3 секунды; Запись экрана не нужна)*.

**Удаление:** `./scripts/uninstall.sh`

---

MIT License — see [LICENSE](LICENSE).
