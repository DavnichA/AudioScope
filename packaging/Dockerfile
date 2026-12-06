FROM public.ecr.aws/docker/library/rust:slim-bookworm
RUN apt-get update && apt-get install -y --no-install-recommends build-essential pkg-config libasound2-dev libudev-dev libx11-dev libxi-dev libxcursor-dev libxrandr-dev libxinerama-dev libxkbcommon-dev libwayland-dev libgl1-mesa-dev clang cmake gcc-mingw-w64-x86-64 g++-mingw-w64-x86-64 nsis zip && rm -rf /var/lib/apt/lists/*
RUN rustup target add x86_64-pc-windows-gnu
WORKDIR /work
ENV CARGO_TARGET_DIR=/build/target
