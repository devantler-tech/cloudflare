def witness_managed_domain($account; $domain):
  {mode:"managed",type:"cloudflare_r2_managed_domain",name:"witness_discovery",
   provider:"provider[\"registry.opentofu.org/cloudflare/cloudflare\"]",
   instances:[{index_key:"world-at-ruin-witness-discovery",schema_version:0,attributes:{
     account_id:$account,bucket_name:"world-at-ruin-witness-discovery",enabled:false,
     jurisdiction:"default",id:"fixture",bucket_id:"fixture",domain:$domain}}]};
