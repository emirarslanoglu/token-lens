#!/bin/bash
# Tells an agent where to start. Prints only; changes nothing.
echo "Read AGENTS.md before changing anything. It says how to pick work, claim it and check it."
[[ "$(uname)" == Darwin ]] || echo "This isn't a Mac: the app can't be built here. CI builds and tests every pull request."
