# ==============================================================================
#  云瀚官网 —— 静态站点镜像
#  ------------------------------------------------------------------------------
#  构建上下文 = yunhan-web 源码目录（GitHub Actions 里 clone 到 ./site）
#  workflow 会在构建前把本目录的 nginx.conf 复制为 <上下文>/deploy/nginx.conf
#
#  本地调试等价命令：
#    git clone --depth 1 https://gitee.com/yunhaninfo/yunhan-web.git /tmp/site
#    mkdir -p /tmp/site/deploy && cp apps/yunhan-web/nginx.conf /tmp/site/deploy/nginx.conf
#    docker build -f apps/yunhan-web/Dockerfile -t yunhan-web:local /tmp/site
# ==============================================================================
FROM nginx:1.29-alpine

RUN rm -rf /usr/share/nginx/html/*

COPY deploy/nginx.conf /etc/nginx/conf.d/default.conf
COPY . /usr/share/nginx/html/
# 部署配置不属于站点内容，清掉避免被公网访问
RUN rm -rf /usr/share/nginx/html/deploy

EXPOSE 80

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
  CMD wget -q --spider http://127.0.0.1/ || exit 1
