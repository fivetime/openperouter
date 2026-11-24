ARG FRR_IMAGE=quay.io/frrouting/frr:10.7.1
# fivetime/container-networking-plugins branch vlan-optional-ipam: upstream main plus "vlan: make
# IPAM optional for L2-only interfaces", pending in containernetworking/plugins.
ARG CNI_PLUGINS_REPO=https://github.com/fivetime/container-networking-plugins.git
ARG CNI_PLUGINS_VERSION=6e885331a1d724de43162818fbdda246e40923df

# Build CNI plugin binaries
FROM golang:1.26.10 AS cni-plugins-builder

ARG CNI_PLUGINS_REPO
ARG CNI_PLUGINS_VERSION
ARG TARGETOS
ARG TARGETARCH

WORKDIR /cni-plugins
RUN git init && \
    git remote add origin ${CNI_PLUGINS_REPO} && \
    git fetch --depth 1 origin ${CNI_PLUGINS_VERSION} && \
    git checkout FETCH_HEAD
RUN CGO_ENABLED=0 GOOS=${TARGETOS:-linux} GOARCH=${TARGETARCH} ./build_linux.sh \
  -ldflags "-extldflags -static"

# Build the manager binary
FROM golang:1.26.10 AS builder

ARG GIT_COMMIT=dev
ARG GIT_BRANCH=dev
ARG TARGETOS
ARG TARGETARCH

WORKDIR $GOPATH/openperouter
RUN --mount=type=cache,target=/go/pkg/mod/ \
  --mount=type=bind,source=go.sum,target=go.sum \
  --mount=type=bind,source=go.mod,target=go.mod \
  go mod download -x

COPY cmd/ cmd/
COPY api/ api/
COPY internal/ internal/
COPY operator/ operator/
COPY config/ config/

RUN --mount=type=cache,target=/root/.cache/go-build \
  --mount=type=cache,target=/go/pkg/mod \
  --mount=type=bind,source=go.sum,target=go.sum \
  --mount=type=bind,source=go.mod,target=go.mod \
  --mount=type=bind,source=internal,target=internal \
  --mount=type=bind,source=api,target=api \
  --mount=type=bind,source=cmd,target=cmd \
  --mount=type=bind,source=operator,target=operator \
  --mount=type=bind,source=config,target=config \
  CGO_ENABLED=0 GOOS=${TARGETOS:-linux} GOARCH=${TARGETARCH} go build -v -o reloader ./cmd/reloader \
  && \
  CGO_ENABLED=0 GOOS=${TARGETOS:-linux} GOARCH=${TARGETARCH} go build -v -o controller ./cmd/hostcontroller \
  && \
  CGO_ENABLED=0 GOOS=${TARGETOS:-linux} GOARCH=${TARGETARCH} go build -v -o nodemarker ./cmd/nodemarker \
  && \
  CGO_ENABLED=0 GOOS=${TARGETOS:-linux} GOARCH=${TARGETARCH} go build -v -o hostbridge ./cmd/hostbridge \
  && \
  CGO_ENABLED=0 GOOS=${TARGETOS:-linux} GOARCH=${TARGETARCH} go build -v -o operatorbinary ./operator

FROM ${FRR_IMAGE}
WORKDIR /
COPY --from=builder /go/openperouter/reloader .
COPY --from=builder /go/openperouter/controller .
COPY --from=builder /go/openperouter/hostbridge .
COPY --from=builder /go/openperouter/nodemarker .
COPY --from=builder /go/openperouter/operatorbinary ./operator
COPY operator/bindata bindata
COPY --from=cni-plugins-builder /cni-plugins/bin/macvlan /opt/openperouter/cni/bin/
COPY --from=cni-plugins-builder /cni-plugins/bin/ipvlan /opt/openperouter/cni/bin/
COPY --from=cni-plugins-builder /cni-plugins/bin/static /opt/openperouter/cni/bin/
COPY --from=cni-plugins-builder /cni-plugins/bin/dhcp /opt/openperouter/cni/bin/
COPY --from=cni-plugins-builder /cni-plugins/bin/vlan /opt/openperouter/cni/bin/
COPY --from=cni-plugins-builder /cni-plugins/bin/tuning /opt/openperouter/cni/bin/
# Copy FRR startup configuration to the default location
COPY systemdmode/frrconfig/daemons /etc/frr/daemons
COPY systemdmode/frrconfig/vtysh.conf /etc/frr/vtysh.conf
COPY systemdmode/frrconfig/frr.conf /etc/frr/frr.conf

# Hack for https://github.com/FRRouting/frr/issues/23383
#          https://github.com/FRRouting/frr/pull/23382
COPY 0001-tools-frr-reload.py-fix-double-deletion-of-segment-r.patch .
RUN apk update && apk add patch
RUN patch /usr/lib/frr/frr-reload.py 0001-tools-frr-reload.py-fix-double-deletion-of-segment-r.patch

ENTRYPOINT ["/controller"]
