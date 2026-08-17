#!/bin/bash
# Creates test AD objects inside the Samba AD DC container
# Run these from the Pi host, they exec into the running samba_dc container

docker exec -it samba_dc samba-tool ou create "OU=Employees,DC=contoso,DC=local"

docker exec -it samba_dc samba-tool user create jsmith '<PASSWORD>' --given-name=John --surname=Smith --userou=OU=Employees
docker exec -it samba_dc samba-tool user create agarcia '<PASSWORD>' --given-name=Ana --surname=Garcia --userou=OU=Employees

# Intentionally weak password — used later as the target for password-spray testing
docker exec -it samba_dc samba-tool user create bwilson '<WEAK_PASSWORD>' --given-name=Bob --surname=Wilson --userou=OU=Employees

docker exec -it samba_dc samba-tool group create "Finance" --groupou=OU=Employees
docker exec -it samba_dc samba-tool group addmembers Finance jsmith,agarcia
