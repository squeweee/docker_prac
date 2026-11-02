# Зависимости вынесены в отдельный слой: изменение исходников не требует их скачивания.
FROM golang:1.22.12-alpine3.20 AS builder
WORKDIR /build
COPY backend/go.mod backend/go.sum ./
RUN go mod download
COPY backend/ ./
# CGO отключён: бинарнику не нужны libc и другие библиотеки из builder.
RUN CGO_ENABLED=0 GOOS=linux go build -trimpath -ldflags="-s -w" -o /out/app ./main.go

# В runtime отсутствуют компилятор, shell и менеджер пакетов.
FROM gcr.io/distroless/static-debian12:nonroot@sha256:afa5c872c891853ca7fcf1f12c3edb23f7eeef36189728842dd51042ff57f7ab
WORKDIR /app
COPY --from=builder /out/app /app/app
# Статика внутри образа делает его независимым от файлов на хосте.
COPY frontend/ /app/static/
USER 65532:65532
EXPOSE 8080
ENTRYPOINT ["/app/app"]
