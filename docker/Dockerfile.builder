# The build pool's `builder` service: kaniko plus builder/ (an HTTP front end
# that runs one kaniko build at a time). kaniko takes over this container's
# root filesystem while it builds, which is why it isn't in the runner image.
# Everything of ours lives under /kaniko, which kaniko never touches.
FROM golang:1.25 AS build
WORKDIR /src
COPY builder/ ./
RUN go test ./... && CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /builder .

FROM ghcr.io/osscontainertools/kaniko:v1.29.3
COPY --from=build /builder /kaniko/builder
EXPOSE 9000
ENTRYPOINT ["/kaniko/builder"]
