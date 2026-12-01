#!/bin/sh
# X session of the ps4 user (ps4-session.service runs startx, which runs this file).
# /etc/environment (patched Mesa) is already applied by pam_env in the login session.
exec openbox-session
