# OpenBao の再起動が unattended-upgrades と重ならないよう、実行時刻をノードごとにずらす(2026-11-27 の障害の再発防止)。
[Timer]
OnCalendar=
OnCalendar=*-*-* ${upgrade_time_utc}:00
RandomizedDelaySec=${randomized_delay}
Persistent=true
