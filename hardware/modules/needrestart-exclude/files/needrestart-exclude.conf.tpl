# APT の自動更新時、needrestart がこの unit を再起動しないようにする(2026-11-27: unattended-upgrades → needrestart が openbao を再起動し Sealed になった)
%{ for unit_regex in units_regex ~}
$nrconf{override_rc}{qr(^${unit_regex}$)} = 0;
%{ endfor ~}
