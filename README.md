# FastLang

Instant, zero-animation, anti-rollback keyboard layout switcher for macOS, written in **Rust** + native Carbon/Cocoa.

[English](#english) · [Русский](#русский)

---

## English

### Why FastLang exists
Switching keyboard layouts on macOS (especially between Latin and Cyrillic / CJK) has four well-known pain points:
1. **`Fn / Globe` and `Ctrl+Space` lag (250–500 ms)** waiting for the center-screen language HUD animation.
2. **Caps Lock ~100 ms hardware hold delay** — fast taps are silently dropped by macOS.
3. **Layout rollback bug** on macOS Sonoma / Sequoia / Tahoe — after switching to Russian (or another non-ASCII layout), Chrome, Electron, Telegram, and Spotlight often snap back to English on the first keystroke until you click the menu bar manually.
4. **Heavy or closed-source third-party switchers** requiring virtual keyboard drivers or collecting telemetry.

### What FastLang does
- **~1 ms switching with zero popup:** caches Carbon `TISInputSourceRef` handles in memory and switches directly via `TISSelectInputSource` — no center-screen HUD, no animation delay.
- **Anti-Rollback Protection:** verifies the live layout at `+20 ms` / `+85 ms` and listens to `kTISNotifySelectedKeyboardInputSourceChanged`; if macOS reverts the switch, FastLang immediately re-applies and flushes the stuck TSM context.
- **4 clean hotkey modes** *(selectable in menu bar)*:
  - **`Ctrl + Space`** — instant toggle (intercepts before macOS's slow popup HUD)
  - **`Caps Lock`** — **true 0 ms tap** via native HID `UserKeyMapping` (`Caps Lock → F18`, auto-restored on exit; `Shift + Caps Lock` toggles real CAPS LOCK, LED never blinks)
  - **`Left ⌘ → EN · Right ⌘ → RU`** — dedicated 1-tap keys (zero conflict with `⌘C`, `⌘V`, `⌘Tab`)
  - **`⌥ + Shift`** — Windows-style tap toggle (fires immediately on first key release)
- **Minimal & private:** live `EN` / `RU` menu bar badge, 0 external Rust crates, 0 network frameworks (`otool -L`), **no Screen Recording permission required**, ~418 KB binary, 0% idle CPU.

### Install (macOS 14+, Apple Silicon & Intel)
Requires Xcode Command Line Tools (`xcode-select --install`) and [Rust 1.85+](https://rustup.rs/).

```bash
git clone https://github.com/Misko4b/fastlang.git
cd fastlang
./scripts/install.sh
```

**First-run permission (only 1 toggle):**
- **System Settings → Privacy & Security → Accessibility** → enable **FastLang** *(activates automatically in 1–3 seconds; no Screen Recording needed)*.

**Diagnostics / benchmark:** `/Applications/FastLang.app/Contents/MacOS/FastLang --diagnose`  
**Uninstall:** `./scripts/uninstall.sh`

---

## Русский

### Что это и зачем нужно
Стандартное переключение раскладки в macOS (особенно на русский / нелатинские языки) страдает от одних и тех же проблем:
1. **`Fn` и `Ctrl + Space` тормозят (250–500 мс)** и выкидывают всплывающую анимацию посередине экрана.
2. **У `Caps Lock` есть встроенная задержка ~100 мс** — быстрые короткие нажатия macOS просто игнорирует.
3. **Баг отката раскладки** в macOS Sonoma / Sequoia / Tahoe — язык переключился на русский, начинаешь печатать в Chrome / Electron / Telegram / Spotlight, и раскладка молча откатывается обратно на английский, пока не кликнешь в меню-баре вручную.
4. **Сторонние переключатели** либо закрытые/с телеметрией, либо тянут тяжёлые виртуальные драйверы.

### Что делает FastLang
- **Переключение за ~1 мс без анимаций:** кэширует `TISInputSourceRef` в памяти и переключает напрямую через Carbon `TISSelectInputSource` — без окна посередине экрана и без лагов.
- **Защита от отката языка (Anti-Rollback):** проверяет реальную раскладку через `20 мс` и `85 мс` после переключения и ловит системный откат — если macOS вернула английский, мгновенно дожимает нужный язык со сбросом зависшего TSM-контекста.
- **4 режима клавиш** *(выбираются в меню-баре)*:
  - **`Ctrl + Space`** — мгновенный перехват до системного попапа macOS
  - **`Caps Lock`** — **честный 0 мс тап** через нативный HID-ремап (`Caps Lock → F18`, сам восстанавливается при выходе; `Shift + Caps Lock` — обычный CAPS LOCK, лампочка не мигает и первая буква не становится заглавной)
  - **`Left ⌘ → EN · Right ⌘ → RU`** — отдельные клавиши по короткому тапу (`⌘C`, `⌘V`, `⌘Tab` работают как обычно)
  - **`⌥ + Shift`** — как `Alt + Shift` в Windows (срабатывает сразу при отпускании первой клавиши)
- **Минимум нагрузки и 0 телеметрии:** компактный бейдж `EN` / `RU` в меню-баре, 0 сторонних крейтов, 0 сетевых фреймворков (`otool -L`), **Запись экрана вообще не нужна**, бинарник ~418 КБ, 0% CPU в простое.

### Установка (macOS 14+, Apple Silicon и Intel)
Нужны Xcode Command Line Tools (`xcode-select --install`) и [Rust 1.85+](https://rustup.rs/).

```bash
git clone https://github.com/Misko4b/fastlang.git
cd fastlang
./scripts/install.sh
```

**Разрешение при первом запуске (всего 1 галочка):**
- **Системные настройки → Конфиденциальность и безопасность → Универсальный доступ (Accessibility)** → включить **FastLang** *(подхватится само за 1–3 секунды; Запись экрана не требуется)*.

**Проверка скорости и статуса:** `/Applications/FastLang.app/Contents/MacOS/FastLang --diagnose`  
**Удаление:** `./scripts/uninstall.sh`

---

MIT License — see [LICENSE](LICENSE).
