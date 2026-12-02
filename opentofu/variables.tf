# Pool de almacenamiento donde se crean los volúmenes
variable "pool" {
  type        = string
  description = "Pool de libvirt donde están las imágenes base y se crean los clones."
  default     = "default"
}

# Imágenes base (ya presentes en el pool) sobre las que se crean los clones ligeros
variable "imagen_debian" {
  type        = string
  description = "Imagen base Debian 13 para las máquinas bastion, balanceador, web y lxc."
  default     = "debian13-base.qcow2"
}

variable "imagen_ubuntu" {
  type        = string
  description = "Imagen base Ubuntu 26.04 para la máquina bd."
  default     = "ubuntu2604-base.qcow2"
}

# Memoria (MiB) y CPUs de cada máquina
variable "memoria_web" {
  type        = number
  description = "Memoria en MiB de cada servidor web."
  default     = 512
}

variable "memoria_bd" {
  type        = number
  description = "Memoria en MiB de la máquina bd."
  default     = 1024
}

variable "memoria_lxc" {
  type        = number
  description = "Memoria en MiB de la máquina lxc (aloja los contenedores caddy y postgres)."
  default     = 2048
}

variable "memoria_bastion" {
  type        = number
  description = "Memoria en MiB de la máquina bastion."
  default     = 512
}

variable "memoria_balanceador" {
  type        = number
  description = "Memoria en MiB de la máquina balanceador (HAProxy)."
  default     = 512
}

# Escalado horizontal: número de servidores web (web1, web2, ...) detrás de
# HAProxy. El inventario, HAProxy, MariaDB y los cortafuegos se ajustan solos
variable "num_web" {
  type        = number
  description = "Número de servidores web detrás del balanceador."
  default     = 2

  validation {
    condition     = var.num_web >= 1 && var.num_web <= 9
    error_message = "num_web tiene que estar entre 1 y 9 (las webs usan los hosts 10 a 18 de la red de datos)."
  }
}

variable "vcpu" {
  type        = number
  description = "Número de CPUs de cada máquina."
  default     = 1
}

# Clave pública SSH que se instala en las máquinas (la usa Ansible)
variable "clave_ssh" {
  type        = string
  description = "Ruta de la clave pública SSH que se instala en las máquinas."
  default     = "~/.ssh/id_ed25519.pub"
}

# Redes del escenario
variable "red_nat" {
  type        = string
  description = "Direccionamiento de la red NAT con DHCP."
  default     = "192.168.140.0/24"
}

variable "red_datos" {
  type        = string
  description = "Direccionamiento de la red de datos (IP estáticas)."
  default     = "10.0.50.0/24"
}

# IP de cada máquina en la red de datos (número de host dentro de red_datos)
variable "host_datos" {
  type        = map(number)
  description = "Número de host de cada máquina fija en la red de datos."
  default = {
    balanceador = 4
    bastion     = 5
    bd          = 20
    lxc         = 30
  }
}

# Los servidores web van seguidos a partir de este host: web1 = .10, web2 = .11...
variable "host_web_inicio" {
  type        = number
  description = "Número de host del primer servidor web en la red de datos."
  default     = 10
}
