FROM registry.k8s.io/kubectl:v1.38.0 AS kubectl

FROM alpine:3.23
RUN apk add --no-cache bash jq
COPY --from=kubectl /bin/kubectl /usr/local/bin/kubectl
COPY controller.sh /controller.sh
USER 10001:10001
ENTRYPOINT ["bash", "/controller.sh"]
