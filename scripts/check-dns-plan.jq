# Input: the saved plan JSON. $imports[0]: the resolved import list.
# $snapshot[0]: the live zone. Names are compared in their full, lower-case
# form, so a relative or differently written name cannot slip by.
# Only DNS records may change, and nothing is replaced. A DNS record is deleted
# only as a reviewed retirement: a pure delete of a record external-dns does
# not own, whose address the reviewed $retirements[0] list
# (.github/dns-retirements.json) names together with the record's name, type
# and content before the change. Nothing else is ever deleted. Every import is
# known and leaves its record exactly as it is. A created or updated record
# has a known name and an upper-case type, and external-dns owns it neither
# before nor after the change. Its name uses only hostname characters. An
# external-dns ownership record must claim at least one live record. Every live
# record it claims must be one this plan stops managing, or one that nothing
# here manages and that the reviewed $handover[0] list (.github/dns-handover.json)
# names. Otherwise it could hand a mail record, or any other record, to
# external-dns, which would delete it. The list names A, AAAA, CNAME and TXT
# records, underscore names included. It never names an ownership record, a
# certificate challenge, which stays with its issuer, or the apex: external-dns
# names a record's ownership record by splitting the name at its first dot, so
# the apex's would be _externaldns.<type>-devantler.tech, outside the zone. A
# listed record is claimed only by its own typed ownership record. The typeless apex registry name is always refused,
# because it claims every apex record, the Email MX and TXT records included.
#
# Besides DNS records, only the zone settings declared in zone.tf may change:
# the bot management configuration and the zone settings listed below. They
# always exist, so they are imported, never created, and may be updated by the
# reviewed change that imports them.
include "dns-policy" {"search": "./"};

def setting: .type=="cloudflare_bot_management" or
  (.type=="cloudflare_zone_setting" and (((.change.after // .change.before // {}).setting_id // "")|IN(zone_settings[])));
def changed: (.change.before != .change.after) or any(.change.after_unknown|..; .==true);
# Every (name, type) an ownership record could claim, read both typed and typeless.
def claims:
  (.name|fqdn|ltrimstr("_externaldns.")) as $rest |
  [{name:$rest, type:null}] +
  [$rest|capture("^(?<type>[a-z0-9]+)-(?<name>.+)$")|{name, type}];
def hits($claim): (.name|fqdn)==$claim.name and ($claim.type==null or (.type|ascii_downcase)==$claim.type);
def writes: .change.actions==["create"] or .change.actions==["update"];
# $retire: the validated retirement entries, names in their full form.
def retired($retire; $live):
  .change.before as $before | .address as $address |
  .change.actions==["delete"] and .type=="cloudflare_dns_record" and
  ($before|type=="object") and ($before.name|type=="string") and
  ($before.type|type=="string") and ($before.content|type=="string") and
  any($retire[]; .address==$address and .name==($before.name|fqdn) and
    .type==($before.type|ascii_upcase) and .content==$before.content) and
  ($before|owned($live)|not);
. as $plan | $imports[0] as $wanted | $snapshot[0].records as $live |
($handover[0] | if type=="object" and keys==["externalDnsHandover"] and (.externalDnsHandover|type=="array" and length<=20) and
   all(.externalDnsHandover[]; type=="object" and keys==["name","type"] and (.type|IN("A","AAAA","CNAME","TXT")) and
     (.name|type=="string" and test("\\A[A-Za-z0-9_.-]+\\z") and
       (fqdn | .=="devantler.tech" or startswith("_externaldns.") or startswith("_acme-challenge.") | not)))
 then [.externalDnsHandover[] | {name:(.name|fqdn), type:(.type|ascii_downcase)}]
 else error("dns-handover: invalid list") end) as $listed |
($retirements | if length==1 and (.[0] | type=="object" and keys==["retire"] and
     (.retire | type=="array" and length<=20 and
       all(.[]; type=="object" and keys==["address","content","name","type"] and
         (.address|type=="string" and test("\\Acloudflare_dns_record\\.[A-Za-z_][A-Za-z0-9_-]*\\z")) and
         (.name|type=="string" and test("\\A[A-Za-z0-9_.*@-]+\\z")) and
         (.type|IN("A","AAAA","CNAME","MX","TXT")) and
         (.content|type=="string" and length>0)) and
       (map(.address)|length)==(map(.address)|unique|length)))
 then [.[0].retire[] | .name |= fqdn]
 else error("dns-retirements: invalid list") end) as $retire |
[.resource_changes[] | select(.type=="cloudflare_dns_record" and .change.actions!=["forget"]) |
  .change.after // .change.before | select(type=="object") |
  {name:(.name // "" | fqdn), type:(.type // "" | ascii_downcase)}] as $kept |
[.resource_changes[] | select(.type=="cloudflare_dns_record" and .change.actions==["forget"]) | .change.before.id // empty] as $forgotten |
.errored!=true and
((.deferred_changes // [])|length)==0 and
(.resource_changes|type=="array") and
($wanted|type=="array") and ($live|type=="array") and
(($wanted|map(.address)|length)==($wanted|map(.address)|unique|length)) and
all($wanted[];
  . as $import |
  [$plan.resource_changes[]|select(.address==$import.address)] as $matches |
  ($matches|length)==1 and $matches[0].change.importing.id==$import.id) and
all(.resource_changes[];
  . as $resource |
  .mode=="managed" and
  (.change.actions|IN(["no-op"],["create"],["update"],["forget"],["delete"])) and
  (if .change.importing then
     any($wanted[]; .address==$resource.address) and
     (if setting then .change.actions|IN(["no-op"],["update"]) else .change.actions==["no-op"] and (changed|not) end)
   else true end) and
  (if setting then .change.actions|IN(["no-op"],["update"])
   elif .type!="cloudflare_dns_record" then .change.actions==["no-op"]
   elif writes then
     .change.after as $after |
     ($after.name|type=="string") and ($after.type|type=="string") and
     ($after.name|test("\\A[A-Za-z0-9_.*@-]+\\z")) and
     $after.type==($after.type|ascii_upcase) and
     ($after.name|fqdn) != "_externaldns.devantler.tech" and
     (if .change.actions==["update"] then (.change.before|owned($live)|not) else true end) and
     (if ($after.type=="TXT" and ($after.name|fqdn|startswith("_externaldns."))) then
        ($after|claims) as $claims |
        [$live[] | . as $r | select(any($claims[]; . as $c | $r|hits($c)))] as $claimed |
        ($claimed|length)>0 and
        all($claimed[]; (.id|IN($forgotten[])) or
          ({name:(.name|fqdn), type:(.type|ascii_downcase)} as $record |
            ($record|IN($listed[])) and ($after.name|fqdn)=="_externaldns."+$record.type+"-"+$record.name)) and
        all($claims[]; . as $claim |
          all($kept[]; .name!=$claim.name or ($claim.type!=null and .type!=$claim.type)))
      else ($after|owned($live)|not) end)
   elif .change.actions==["delete"] then retired($retire; $live)
   else true end))
