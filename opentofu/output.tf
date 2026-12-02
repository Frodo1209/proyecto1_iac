# IP de cada máquina: la de la red NAT (DHCP) y la de la red de datos (estática)
output "maquinas" {
  value = {
    for k, d in libvirt_domain.maquina : k => {
      ip_nat   = try(d.network_interface[0].addresses[0], "No disponible")
      ip_datos = local.ip_datos[k]
    }
  }
}

# Línea para el /etc/hosts del anfitrión: la aplicación se publica en el balanceador
output "etc_hosts" {
  value = "${try(libvirt_domain.maquina["balanceador"].network_interface[0].addresses[0], "No disponible")}   www.fran.org"
}
