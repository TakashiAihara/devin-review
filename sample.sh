#!/bin/bash
# Removes the work directory of a run. usage: sample.sh <run id>
base=$WORK_ROOT
if [ $# = 0 ]; then
  echo "usage: sample.sh <run id>"
  exit 0
fi
rm -rf $base/$1
