# ==============================================================================
#  yunhan-visit-counter —— 访问量计数服务镜像
#  构建上下文 = 本目录（visit-counter/），由 .github/workflows/deploy-visit-counter.yml 构建推送
#  本地调试：
#    docker build -t yunhan-visit-counter:local visit-counter/
# ==============================================================================
FROM golang:1.22-alpine AS build

WORKDIR /src
COPY go.mod ./
COPY main.go ./
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/visit-counter .

FROM alpine:3.20

RUN adduser -D -H -u 10001 app
COPY --from=build /out/visit-counter /usr/local/bin/visit-counter

USER app
EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
  CMD wget -q --spider http://127.0.0.1:8080/healthz || exit 1

ENTRYPOINT ["/usr/local/bin/visit-counter"]
