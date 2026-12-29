FROM public.ecr.aws/docker/library/golang:1.26-alpine AS build
WORKDIR /src
COPY go.mod main.go ./
ARG VERSION=dev
RUN CGO_ENABLED=0 go build -trimpath -ldflags "-s -w -X main.version=${VERSION}" -o /booking .

FROM scratch
COPY --from=build /booking /booking
USER 10001:10001
EXPOSE 8080
ENTRYPOINT ["/booking"]
