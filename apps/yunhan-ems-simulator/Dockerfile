# syntax=docker/dockerfile:1
# ==============================================================================
#  yunhan-ems-simulator —— 模拟器 Web 操作台（headless Linux 容器）
# ------------------------------------------------------------------------------
#  构建上下文：yunhan-ems-simulator 源码根目录
#  容器内运行 `ems-sim web --auto-connect`，不启动 egui 桌面窗口，
#  但 eframe/egui 是 sim-desktop 的硬依赖，Linux 编译需要 X11/Wayland/ALSA 头文件。
#  运行时仅用 web 子命令（axum HTTP 服务），不访问显示设备，故 runtime 只需带
#  对应的运行库即可，不需要 X server。
#
#  镜像推送到 ${IMAGE_REGISTRY}/yunhan-ems-simulator:<commit SHA 12位>。
# ==============================================================================

ARG RUST_VERSION=1.99.1

FROM rust:${RUST_VERSION}-slim-bookworm AS builder
RUN apt-get update \
    && apt-get install --no-install-recommends -y \
        pkg-config libssl-dev ca-certificates \
        libxkbcommon-dev libwayland-dev libx11-dev libxrandr-dev libxi-dev \
        libxcursor-dev libxinerama-dev libgl1-mesa-dev libasound2-dev \
        libudev-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /work
COPY . /work
RUN cargo build --release -p sim-desktop --bin ems-sim \
    && cp target/release/ems-sim /work/ems-sim \
    && chmod +x /work/ems-sim

FROM debian:bookworm-slim AS runtime
RUN apt-get update \
    && apt-get install --no-install-recommends -y \
        ca-certificates tzdata curl wget \
        libxkbcommon0 libwayland-client0 libx11-6 libxrandr2 libxi6 \
        libxcursor1 libxinerama1 libgl1 libasound2 libudev1 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY --from=builder /work/ems-sim /app/ems-sim
COPY templates /app/templates
COPY contract.lock.json /app/contract.lock.json
COPY entrypoint.sh /app/entrypoint.sh
RUN chmod +x /app/entrypoint.sh

EXPOSE 80
ENV TZ=Asia/Shanghai
ENTRYPOINT ["/app/entrypoint.sh"]
