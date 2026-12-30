#!/bin/zsh
# Generate Unpleasant.xcodeproj from project.yml (brew install xcodegen).
set -e
source "${0:A:h}/env.sh"
xcodegen generate --quiet
