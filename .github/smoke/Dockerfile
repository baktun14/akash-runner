FROM alpine:3.22
RUN apk add --no-cache libstdc++ && adduser -D -u 1001 app && date > /built && chown app /built
USER 1001
