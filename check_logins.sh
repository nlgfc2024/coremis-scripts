#!/usr/bin/env bash
# Checks the two logins the RMEP and UPG imports use. Nothing is saved.

echo "=== 1. PWP login (used by the RMEP import) ==="
read -r -p "PWP username (e.g. Admin): " PWP_USER
read -r -s -p "PWP password (typing is hidden): " PWP_PASS; echo
RESULT=$(python3 -c 'import json,sys; print(json.dumps({"query":"mutation($u:String!,$p:String!){tokenAuth(username:$u,password:$p){token}}","variables":{"u":sys.argv[1],"p":sys.argv[2]}}))' "$PWP_USER" "$PWP_PASS" \
  | curl -s https://uat.leopard.malawiubr.org/api/graphql -H 'Content-Type: application/json' --data @-)
if echo "$RESULT" | grep -q '"token": *"ey'; then
  echo "PWP login: OK"
else
  echo "PWP login: FAILED -> $(echo "$RESULT" | cut -c1-200)"
fi
unset PWP_PASS

echo
echo "=== 2. MSR login (used by the UPG import and location import) ==="
read -r -p "MSR username (email): " MSR_USER
read -r -s -p "MSR password (typing is hidden): " MSR_PASS; echo
CODE=$(curl -s -o /dev/null -w "%{http_code}" -u "$MSR_USER:$MSR_PASS" "https://malawiubr.org/api/v2/get_geo_locations")
if [ "$CODE" = "401" ] || [ "$CODE" = "403" ]; then
  echo "MSR login: FAILED (HTTP $CODE) -> wrong username/password, or the account is locked"
elif [ "$CODE" = "000" ]; then
  echo "MSR login: could not reach malawiubr.org (network problem, not the password)"
else
  echo "MSR login: OK (HTTP $CODE)"
fi
unset MSR_PASS