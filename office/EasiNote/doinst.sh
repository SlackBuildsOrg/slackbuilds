#!/bin/sh

# Only refresh the desktop and icon caches; /etc/hosts is left untouched,
# so the system-wide IPv6 and DNS behaviour stays exactly as Slackware ships it.
# noipv6.so is loaded only by /usr/bin/easinote via LD_PRELOAD, keeping its
# scope limited to the EasiNote process tree.
if [ -x /usr/bin/update-desktop-database ]; then
  /usr/bin/update-desktop-database -q usr/share/applications >/dev/null 2>&1
fi
# Only refresh the icon cache if the package actually shipped one; running
# gtk-update-icon-cache -f unconditionally would leave an unowned
# icon-theme.cache behind in /usr/share/icons/hicolor.
if [ -e usr/share/icons/hicolor/icon-theme.cache ]; then
  if [ -x /usr/bin/gtk-update-icon-cache ]; then
    /usr/bin/gtk-update-icon-cache -f -t usr/share/icons/hicolor >/dev/null 2>&1
  fi
fi
if [ -x /usr/bin/update-mime-database ]; then
  /usr/bin/update-mime-database usr/share/mime >/dev/null 2>&1
fi
