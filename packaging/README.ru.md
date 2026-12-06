# Локальная упаковка AudioScope 0.3.2

Git и GitHub не требуются. Исходники приложения находятся в этой папке проекта.

## macOS

Запустите `./scripts/package-macos.sh`. Результат: DMG и ZIP в `dist/`.
Текущая сборка предназначена для Apple Silicon и macOS 13+. Для Intel нужна отдельная сборка x86_64-apple-darwin.
Пакет подписывается локальной ad-hoc подписью. Публичной подписи Developer ID и нотариализации нет.

## Windows x64

На Windows установите Rust (MSVC toolchain), Visual Studio Build Tools с C++ и NSIS.
В PowerShell запустите `./scripts/package-windows.ps1`.
Результат: установщик EXE и переносимый ZIP в `dist/`.
Установка выполняется для текущего пользователя, создаёт ярлыки и пункт удаления.
Цифрового сертификата издателя нет. Для нативной MSVC-сборки запускайте скрипт из Developer PowerShell, где доступен Windows SDK resource compiler rc.exe.

## Linux (Debian/Ubuntu)

Нужны Rust, pkg-config, build-essential, libasound2-dev, libudev-dev, libx11-dev,
libxi-dev, libxcursor-dev, libxrandr-dev, libxinerama-dev, libxkbcommon-dev,
libwayland-dev и libgl1-mesa-dev, а также dpkg-deb.
Запустите `./scripts/package-linux.sh`.
Результат: DEB и переносимый tar.gz. Установка: `sudo apt install ./AudioScope-0.3.2-Linux-amd64.deb`.
Сборка на Debian 12 требует glibc не старее Debian 12. Переносимый архив не включает системные библиотеки.

## Сборка Linux и Windows в Docker на Mac

`docker build --platform linux/amd64 -t audioscope-packaging:0.3.2 -f packaging/Dockerfile .`

`docker run --platform linux/amd64 --rm -v "$PWD:/work" -v audioscope-build:/build audioscope-packaging:0.3.2 ./scripts/package-container.sh`

Linux/Windows установщики требуют проверки на реальных целевых системах.

## Готовые файлы этой сборки

- macOS Apple Silicon: AudioScope-0.3.2-macOS-arm64.dmg
- Windows 10/11 x64: AudioScope-0.3.2-Windows-x64-Setup.exe
- Debian 12 / совместимые Ubuntu x64: AudioScope-0.3.2-Linux-amd64.deb

Также подготовлены переносимые архивы и архив исходников.
DMG проверен hdiutil, структура и зависимости DEB проверены в Linux-контейнере;
Linux-приложение успешно обработало тестовый WAV. Windows EXE и установщик собраны,
проверены ресурсы/зависимости; запуск и установка на настоящем Windows пока не проверены.
Сборки Intel Mac, Linux ARM и Windows ARM в этот комплект не входят.
