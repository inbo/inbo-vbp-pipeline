# syntax=docker/dockerfile:1.14.0
ARG BUILDPLATFORM=linux/amd64

# What is built: one source of truth, used for the checkout AND the labels of the final image.
# COMMIT must be a full commit SHA (checked after the checkout).
ARG SOURCE=https://github.com/inbo/vbp-gbif-pipelines.git
# Branch conservation-list-fields
ARG COMMIT=1f2c4546279036e0b24a29fa2eb9be07510071db
# pipelines-parent version at COMMIT (root pom.xml), used for the labels (checked in the builder)
ARG APP_VERSION=3.2.14-SNAPSHOT

FROM --platform=${BUILDPLATFORM} maven:3.9-amazoncorretto-17 AS custom-maven-17

RUN mkdir ~/.m2
COPY settings.xml /root/.m2/settings.xml

#trivy:ignore:DS-0015
RUN --mount=type=cache,target=/var/cache/yum,sharing=locked \
  yum -y install git unzip

# Download and unzip aws x-ray agent for easy copy to runtime images
RUN mkdir /opt/aws-xray-agent \
  && curl -fL https://github.com/aws/aws-xray-java-agent/releases/latest/download/xray-agent.zip -o /opt/aws-xray-agent/xray-agent.zip \
  && unzip /opt/aws-xray-agent/xray-agent.zip -d /opt/aws-xray-agent \
  && rm /opt/aws-xray-agent/xray-agent.zip

FROM --platform=${BUILDPLATFORM} custom-maven-17 AS builder

ARG SOURCE
ARG COMMIT
ARG APP_VERSION
ARG SOURCE_DATE_EPOCH

WORKDIR /app
# Full clone (not shallow): COMMIT does not have to be a branch head
RUN git clone -q ${SOURCE} . \
  && git checkout -q ${COMMIT} \
  && test "$(git rev-parse HEAD)" = "${COMMIT}" \
  && grep -q "<version>${APP_VERSION}</version>" pom.xml \
  || { echo "Checkout of ${COMMIT} failed or APP_VERSION ${APP_VERSION} is not in pom.xml" >&2; exit 1; }

#trivy:ignore:DS-0013
RUN --mount=type=cache,target=/root/.m2/repository \
  mvn --batch-mode --no-transfer-progress \
  clean install \
  -Dspotless.check.skip=true -Dmaven.test.skip=true -Dmaven.site.skip=true -Dmaven.javadoc.skip=true \
  -pl '!gbif/ingestion/ingestion-integration-tests-hbase,!gbif/coordinator/tasks-integration-tests-hbase,!gbif/coordinator/tasks-integration-tests' \
  -Dproject.build.outputTimestamp=${SOURCE_DATE_EPOCH} \
  -T 10 -U \
  && cd livingatlas \
  && mvn --batch-mode --no-transfer-progress \
  clean package -P livingatlas-artifacts \
  -Dspotless.check.skip=true -Dmaven.test.skip=true -Dmaven.site.skip=true -Dmaven.javadoc.skip=true \
  -Dproject.build.outputTimestamp=${SOURCE_DATE_EPOCH} \
  -T 10 -U

# --- runtime files ----------------------------------------------------------
# Only copy what the batch jobs need at runtime into the final image, instead
# of the whole source/build tree (other modules' target/ dirs, the
# pipelines-validator-ws Spring Boot jar, the migration/bitmap jars and
# build-repo/ only add vulnerable libraries to the image).
# `la-pipelines` runs in non-PROD mode from /app/livingatlas/scripts and needs:
# - scripts/ (la-pipelines, sourced logging_lib.sh)
# - ../pom.xml (the version is read from it to find the jar)
# - ../configs/ (default --config when none is given, e.g. sample/solr jobs)
# - ../pipelines/src/main/resources/logback.xml (existence is checked) and
#   log4j.properties (kept for scripts that point LOG_CONFIG at it)
# - ../pipelines/target/pipelines-<version>-shaded.jar (also copied out of the
#   image by the terraform jar.tf for EMR)
FROM builder AS runtime-files
ARG APP_VERSION
RUN mkdir -p /dist/livingatlas/pipelines/target /dist/livingatlas/pipelines/src/main/resources \
  && cp -a /app/livingatlas/scripts /app/livingatlas/configs /app/livingatlas/pom.xml /dist/livingatlas/ \
  && cp -a /app/livingatlas/pipelines/src/main/resources/logback.xml /app/livingatlas/pipelines/src/main/resources/log4j.properties /dist/livingatlas/pipelines/src/main/resources/ \
  && cp -a /app/livingatlas/pipelines/target/pipelines-${APP_VERSION}-shaded.jar /dist/livingatlas/pipelines/target/

# --- docopts builder --------------------------------------------------------
# Upstream docopts v0.6.4 releases are inconsistent across architectures:
# the `docopts_linux_arm` asset is a 32-bit ARM EABI5 binary, not aarch64,
# which breaks on AWS Graviton with
# `/usr/bin/docopts: cannot execute binary file: Exec format error`.
# To avoid any ambiguity we always build docopts from source for the current
# $TARGETPLATFORM and copy the resulting binary into the final image.
#
# We pin this stage to $BUILDPLATFORM and cross-compile via GOARCH so we
# never run the Go toolchain under qemu emulation (which crashes with
# SIGSEGV in the Go runtime).
FROM --platform=$BUILDPLATFORM golang:1.27-alpine AS docopts-builder
ARG TARGETOS
ARG TARGETARCH
RUN apk add --no-cache git ca-certificates
WORKDIR /src
RUN git clone --depth 1 --branch v0.6.4-with-no-mangle-double-dash \
  https://github.com/docopt/docopts.git . \
  && go mod init github.com/docopt/docopts 2>/dev/null || true \
  && go get github.com/docopt/docopt-go \
  && CGO_ENABLED=0 GOOS=${TARGETOS} GOARCH=${TARGETARCH} \
  go build -ldflags='-s -w' -o /out/docopts docopts.go
# ---------------------------------------------------------------------------

FROM amazoncorretto:17 AS os-base

# Amazon Linux 2023 repositories are locked to the release of the base image,
# so a plain `dnf upgrade` misses fixes published after that release:
# --releasever=latest upgrades to the latest release.
# This stage is never taken from the cache (no-cache-filter in docker-bake.hcl),
# otherwise the cached layer keeps the packages of the first build.
#trivy:ignore:DS-0015
RUN --mount=type=cache,target=/var/cache/yum,sharing=locked \
  dnf upgrade -y --releasever=latest && \
  dnf install -y \
  nano \
  file \
  unzip \
  which \
  shadow-utils

FROM os-base

RUN mkdir /data && chown 1000:1000 /data
VOLUME /data
RUN chmod 777 /tmp
VOLUME /tmp

ARG TARGETARCH

ARG YQ_VERSION=v4.55.1
RUN curl -fsSL -o /usr/bin/yq https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/yq_linux_$TARGETARCH \
  && chmod +x /usr/bin/yq \
  && file /usr/bin/yq

# docopts: built from source in the `docopts-builder` stage above for the
# current $TARGETPLATFORM (see comment there for the reason).
COPY --from=docopts-builder /out/docopts /usr/bin/docopts
RUN chmod +x /usr/bin/docopts && file /usr/bin/docopts

RUN case "$TARGETARCH" in amd64) AWS_ARCH=x86_64 ;; arm64) AWS_ARCH=aarch64 ;; *) echo "Unsupported arch $TARGETARCH" >&2; exit 1 ;; esac \
  && cd /tmp \
  && curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-${AWS_ARCH}.zip" -o awscliv2.zip \
  && unzip -q awscliv2.zip \
  && ./aws/install \
  && rm -rf awscliv2.zip aws

# Create the user
RUN groupadd --gid 1000 app \
  && useradd --uid 1000 --gid 1000 -m -d /app app

USER 1000

ARG SOURCE
ARG COMMIT
ARG APP_VERSION
LABEL org.opencontainers.image.source=${SOURCE}
LABEL org.opencontainers.image.revision=${COMMIT}
LABEL org.opencontainers.image.version=${APP_VERSION}

COPY --from=runtime-files --chown=1000:1000 /dist /app

WORKDIR /app/livingatlas/scripts

COPY log4j.properties /app/livingatlas/configs/log4j.properties
ENV LOG_CONFIG="/app/livingatlas/configs/log4j.properties"
ENV EXTRA_JVM_CLI_ARGS="--add-opens=java.base/java.lang=ALL-UNNAMED \
  --add-opens=java.base/java.lang.invoke=ALL-UNNAMED \
  --add-opens=java.base/java.lang.reflect=ALL-UNNAMED \
  --add-opens=java.base/java.io=ALL-UNNAMED \
  --add-opens=java.base/java.net=ALL-UNNAMED \
  --add-opens=java.base/java.nio=ALL-UNNAMED \
  --add-opens=java.base/java.util=ALL-UNNAMED \
  --add-opens=java.base/java.util.concurrent=ALL-UNNAMED \
  --add-opens=java.base/java.util.concurrent.atomic=ALL-UNNAMED \
  --add-opens=java.base/sun.nio.ch=ALL-UNNAMED \
  --add-opens=java.base/sun.nio.cs=ALL-UNNAMED \
  --add-opens=java.base/sun.security.action=ALL-UNNAMED \
  --add-opens=java.base/sun.util.calendar=ALL-UNNAMED \
  --add-opens=java.security.jgss/sun.security.krb5=ALL-UNNAMED \
  --add-exports=java.desktop/sun.awt=ALL-UNNAMED \
  --add-exports=java.desktop/com.sun.imageio.spi=ALL-UNNAMED \
  --add-exports=java.desktop/sun.swing=ALL-UNNAMED \
  --add-opens=java.desktop/javax.imageio.spi=ALL-UNNAMED \
  -Dlog4j.configuration=file://${LOG_CONFIG} \
  -Dlog4j.configurationFile=file://${LOG_CONFIG}"

ENTRYPOINT ["bash", "-c"]

