# Contributing

Tempo is a personal project but contributions are welcome.

## Setup

### Backend

```bash
cd backend
go mod download
MUSIC_DIR=/path/to/music go run ./cmd/server
```

Requires taglib C library installed:
- macOS: `brew install taglib`
- Ubuntu: `apt install libtagc0-dev`
- Alpine: `apk add taglib-dev`

### Frontend

```bash
cd frontend
flutter pub get
flutter run
```

## Code style

- Go: `go fmt`, `go vet`, `go test -race ./...`
- Flutter: `flutter analyze`
- Docs: `python3 -m unittest discover -s .github/tests` checks the README's environment variable and route tables against the code, so change both together

## Pull requests

1. Fork and branch from `dev`
2. Keep changes focused — one feature or fix per PR
3. Test on a real device if touching audio/playback
4. Backend or Docker changes: run `scripts/test-docker.sh` (builds the image, scans a fixture library, checks size, non-root user, health and the upgrade path)
