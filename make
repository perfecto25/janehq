#!/bin/bash

crystal build src/server.cr -o bin/janehq
source .env
./bin/janehq