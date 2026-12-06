#!/bin/sh

# Update the desktop database:
if [ -x usr/bin/update-desktop-database ]; then
  chroot . /usr/bin/update-desktop-database -q usr/share/applications >/dev/null 2>&1
fi

# Update the icon cache only if the cache file already exists:
if [ -e usr/share/icons/hicolor/icon-theme.cache ] && [ -x usr/bin/gtk-update-icon-cache ]; then
  chroot . /usr/bin/gtk-update-icon-cache -q -t -f usr/share/icons/hicolor >/dev/null 2>&1
fi
