# Shared record-name and external-dns ownership rules for imports and plans.
def zone_settings: ["email_obfuscation", "nel"];
def fqdn: ascii_downcase | rtrimstr(".") |
  if .=="@" then "devantler.tech"
  elif .=="devantler.tech" or endswith(".devantler.tech") then .
  else .+".devantler.tech" end;
def owned($records):
  (.name|fqdn) as $name | (.type|ascii_downcase) as $type |
  any($records[]; (.name|fqdn) as $marker |
    .type=="TXT" and ($marker=="_externaldns."+$name or $marker=="_externaldns."+$type+"-"+$name));
