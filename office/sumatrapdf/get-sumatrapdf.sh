#!/bin/sh


# This script downloads the latest master branch
# to extract information to use elsewhere e.g.
# VERSION=${DATE}_${HEADISAT}
# https://github.com/......./${COMMIT_ID}.tar.gz

# Clear download area:
rm -rf sumatrapdf

# Clone repository:
git clone git@github.com:sumatrapdfreader/sumatrapdf.git

COMMIT_ID="$( cd sumatrapdf && git log -1 --format=%H )"
HEADISAT="$( cd sumatrapdf && git log -1 --format=%h )"
DATE="$( cd sumatrapdf && git log -1 --format=%cd --date=format:%Y%m%d )"

echo "DATE = $DATE"
echo "HEADISAT = $HEADISAT"
echo "COMMIT_ID = $COMMIT_ID"
