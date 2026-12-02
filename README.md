# Proyecto 1 - Infraestructura como código

Despliegue de una aplicacion web con base de datos [guestbook_php](https://github.com/josedom24/guestbook_php) sobre KVM/libvirt, servida por varios servidores web detrás de un balanceador **HAProxy**, y de una segunda aplicación de prueba (un tablón de notas) en contenedores **LXC** con **Caddy** y **PostgreSQL**:

- **OpenTofu** nos ayudara a crear el escenario.
- **Ansible** configurara las máquinas y desplegara la aplicación.

El escenario se podra destruir y levantar en cualquier momento con **dos simples comandos**

---

## Esquema del escenario

```
                       Anfitrión (192.168.140.1)
                                │  http://www.fran.org
   ┌──────────────┬─────────────┴─┬───────────────┬──────────────┐  p1-nat 192.168.140.0/24
   │              │               │               │              │  NAT + DHCP (salida a internet)
┌──┴──────┐ ┌─────┴───────┐ ┌─────┴─────┐   ┌─────┴─────┐ ┌──────┴──────┐
│ bastion │ │ balanceador │ │   web1    │...│   webN    │ │     bd      │
│ SSH     │ │   HAProxy   │ │Apache+PHP │   │Apache+PHP │ │   MariaDB   │
└──┬──────┘ └─────┬───────┘ └─────┬─────┘   └─────┬─────┘ └──────┬──────┘
 .5│            .4│          .10  │       .9+N    │          .20 │
   └──────────────┴───────────────┴───────────────┴──────────────┘  p1-datos 10.0.50.0/24
                     red muy aislada (sin DHCP ni salida)
```

Las peticiones entran por el balanceador (puerto 80 de su IP NAT) y HAProxy
las reparte por la red de datos entre `web1` ... `webN`, que usan la misma
MariaDB. El número de webs lo decide la variable `num_web` de OpenTofu.

La máquina `lxc` está en las mismas redes (`192.168.140.x` y `10.0.50.30`) y dentro tiene sus propios contenedores:

```
                   p1-nat (192.168.140.x)
                          │ eth0 :80
 ┌────────────────────────┴──────────────────────────┐
 │ lxc (Debian 13)        │ DNAT :80 -> 10.0.3.10:80 │
 │                        │                          │
 │      lxcbr0 10.0.3.1 ──┴──────────┐  NAT + DHCP   │
 │        │                          │  (lxc-net)    │
 │ ┌──────┴───────┐          ┌───────┴──────┐        │
 │ │    caddy     │  :5432   │   postgres   │        │
 │ │  10.0.3.10   │ ───────> │  10.0.3.20   │        │
 │ │Caddy+PHP-FPM │          │ PostgreSQL 17│        │
 │ └──────────────┘          └──────────────┘        │
 └───────────────────────────────────────────────────┘
```

| Máquina | Sistema      | Red `p1-nat` (DHCP) | Red `p1-datos` (estática) | Función                 |
|---------|--------------|---------------------|---------------------------|-------------------------|
| `balanceador` | Debian 13 | 192.168.140.x  | 10.0.50.4                 | HAProxy: reparte entre las webs |
| `web1`...`webN` | Debian 13 | 192.168.140.x | 10.0.50.10, .11...       | Apache + PHP, aplicación |
| `bd`    | Ubuntu 26.04 | 192.168.140.x       | 10.0.50.20                | MariaDB                 |
| `lxc`   | Debian 13    | 192.168.140.x       | 10.0.50.30                | Contenedores LXC caddy y postgres |
| `bastion` | Debian 13  | 192.168.140.x       | 10.0.50.5                 | Único punto de entrada por SSH |

* Todas las máquinas son **clones ligeros** (backing store) de las imágenes base del pool `default`.
* MariaDB **solo escucha en 10.0.50.20** y el usuario `guestbook` **solo puede conectarse desde las IP de las webs** (10.0.50.10, .11...).
* Cada interfaz tiene una MAC fija y cloud-init la reconoce por la MAC, así la configuración de red es igual en Debian (`ens3`) y en Ubuntu (`enp1s0`): siempre queda `eth0` (NAT) y `eth1` (datos).

## Requisitos

* OpenTofu, libvirt/KVM y Ansible (con las colecciones `community.mysql` y `community.general`: `ansible-galaxy collection install -r ansible/requirements.yaml`).
* En el pool `default` de libvirt, las imágenes base `debian13-base.qcow2` y `ubuntu2604-base.qcow2` (redimensionadas). Se pueden cambiar con las variables `imagen_debian` e `imagen_ubuntu`.
* El fichero `ansible/.vault_pass` con la contraseña de Ansible Vault (no está en el repositorio, ver [Bastionado](#bastionado-bastión-ssh-cortafuegos-y-vault)).
* Una clave SSH en `~/.ssh/id_ed25519.pub` (variable `clave_ssh`): OpenTofu la mete en las máquinas con cloud-init y Ansible la usa para entrar.

## Despliegue

```bash
cd opentofu
tofu init        # solo la primera vez
tofu apply
cd ../ansible
ansible-playbook site.yaml
```

`tofu apply` crea las redes, los discos, las máquinas y además **genera el inventario `ansible/hosts`** a partir de las IP que ha dado el DHCP (`opentofu/inventario.tf` + `inventario.tftpl`), con los grupos `bastion`, `balanceadores`, `servidores_web` (una línea por cada web), `servidores_bd` y `servidores_lxc`. Ansible entra al bastión por su IP NAT y al resto a través del bastión, por su IP de la red de datos. El playbook espera a que las máquinas terminen de arrancar antes de configurarlas.

Para acceder a la aplicación, añade al `/etc/hosts` del anfitrión la IP NAT del **balanceador** (la línea completa sale en `tofu output etc_hosts`):

```
192.168.140.x   www.fran.org
```

y abre <http://www.fran.org>.

El tablón de notas de la máquina `lxc` se abre directamente con su IP NAT: `http://192.168.140.x` (Caddy responde a cualquier nombre en el puerto 80).

Para destruir el escenario: `tofu destroy` (en `opentofu/`).

## Máquina lxc: Caddy y PostgreSQL en contenedores

Se usa **LXC clásico** (`lxc-create`, `lxc-start`, `lxc-attach`), sin LXD ni Incus:

* **Red**: `lxc-net` crea el puente `lxcbr0` (`10.0.3.0/24`) con NAT y un dnsmasq que da DHCP y DNS. Cada contenedor tiene una **MAC fija** en su configuración y dnsmasq le asigna siempre la misma IP (`/etc/lxc/dnsmasq.conf`): `caddy` 10.0.3.10 y `postgres` 10.0.3.20.
* **Contenedores**: se crean con la plantilla `download` (Debian 13 de images.linuxcontainers.org), arrancan con la máquina (`lxc.start.auto = 1`) y son privilegiados (los crea root).
* **postgres**: PostgreSQL 17 escucha en la red de los contenedores y `pg_hba.conf` solo deja entrar al usuario `notas` desde 10.0.3.10 (el contenedor caddy). No es accesible desde fuera de la máquina `lxc`.
* **caddy**: Caddy sirve la aplicación con `php_fastcgi` hacia PHP-FPM (`php-pgsql`). `config.php` está fuera del DocumentRoot, en `/etc/notas/`.
* **Acceso desde fuera**: el servicio `lxc-dnat` carga una tabla de nftables propia (`/etc/lxc/lxc-dnat.nft`) que redirige el puerto 80 de `eth0` al contenedor caddy. No se activa `nftables.service`, porque su `flush ruleset` borraría las reglas de `lxc-net`.
* **Cómo configura Ansible los contenedores**: se conecta solo a la máquina `lxc`. Los ficheros de configuración se escriben directamente en el rootfs de cada contenedor (`/var/lib/lxc/<nombre>/rootfs/...`) y los comandos se ejecutan dentro con `lxc-attach` (variable `lxc_exec`). Así los contenedores no necesitan SSH.
* **La aplicación** es un tablón de notas (`ansible/roles/lxc_caddy/files/index.php`): muestra el contenedor y la versión de PostgreSQL a la que se conecta, y permite publicar y borrar notas.

Comprobaciones:

```bash
ssh -J debian@<ip_bastion> debian@10.0.50.30 sudo lxc-ls -f   # caddy y postgres RUNNING con su IP
curl -s http://<ip_lxc> | grep conectado                      # la aplicación llega a PostgreSQL

# PostgreSQL rechaza al usuario notas si no viene del contenedor caddy
ssh -J debian@<ip_bastion> debian@10.0.50.30 "sudo lxc-attach -n postgres -- psql -h 10.0.3.20 -U notas notas"
#   -> no pg_hba.conf entry for host "10.0.3.20"
```

## Bastionado: bastión SSH, cortafuegos y Vault

Segunda modificación: endurecer la seguridad de todo el escenario.

* **Máquina bastión** (`bastion`, Debian 13, 512 MiB): es la **única** máquina a la que se puede entrar por SSH desde el anfitrión. A `balanceador`, las webs, `bd` y `lxc` solo se llega desde el bastión por la red de datos. El inventario que genera OpenTofu ya hace el salto (`ProxyCommand` en `[internas:vars]`).
* **SSH endurecido** en todas las máquinas (rol `ssh`, `/etc/ssh/sshd_config.d/10-bastionado.conf`): sin `root`, sin contraseñas (solo clave), `AllowUsers` con el usuario de cada máquina, 3 intentos y sin reenvíos. Solo el bastión permite `AllowTcpForwarding`, que es lo que necesita el salto. La plantilla se valida con `sshd -t` antes de instalarse.
* **fail2ban** en el bastión (rol `bastion`): tras 3 fallos de SSH en 10 minutos, la IP queda bloqueada 1 hora. Lee los intentos del journal y bloquea con nftables. El anfitrión nunca se bloquea.
* **Cortafuegos nftables** en todas las máquinas (rol `cortafuegos`), con **política de denegar por defecto**:

  | Máquina   | Se permite la entrada de                                            |
  |-----------|---------------------------------------------------------------------|
  | `bastion` | SSH solo desde el anfitrión (`192.168.140.1`)                        |
  | `balanceador` | HTTP (80) por la red NAT · estadísticas de HAProxy (8404) y SSH solo desde el bastión |
  | `web1`...`webN` | HTTP (80) solo desde el balanceador por la red de datos · SSH solo desde el bastión |
  | `bd`      | MariaDB (3306) solo desde las webs por la red de datos · SSH desde el bastión |
  | `lxc`     | HTTP (80) redirigido al contenedor caddy · DHCP/DNS de `lxcbr0` · SSH desde el bastión |

  Las reglas propias de cada grupo están en `group_vars` (`cortafuegos_entrada` y `cortafuegos_reenvio`). Cada máquina usa una tabla propia (`inet cortafuegos`) sin `flush ruleset`, así no borra las tablas de `lxc-net`, `lxc-dnat` ni fail2ban. Las reglas se cargan con el servicio `cortafuegos` antes de levantar la red (como `nftables.service`) y se validan con `nft -c` antes de instalarse. Lo que se rechaza queda en el log con el prefijo `cortafuegos-entrada:`. Este play va el último en `site.yaml`, cuando ya está todo instalado.
* **Ansible Vault**: las contraseñas de MariaDB y PostgreSQL ya no están en claro. Están en `ansible/group_vars/all/vault.yaml` (cifrado) como `vault_bd_password` y `vault_app_bd_password`, y `vars.yaml` las referencia. `ansible.cfg` lee la contraseña del Vault de `ansible/.vault_pass`, que está en `.gitignore`:

  ```bash
  echo 'contraseña-del-vault' > ansible/.vault_pass && chmod 600 ansible/.vault_pass
  ansible-vault view group_vars/all/vault.yaml      # ver las contraseñas (desde ansible/)
  ansible-vault edit group_vars/all/vault.yaml      # cambiarlas
  ansible-vault rekey group_vars/all/vault.yaml     # cambiar la contraseña del Vault
  ```

Comprobaciones:

```bash
ssh debian@<ip_bastion>                          # entra (solo con clave)
ssh debian@<ip_web1>                             # no responde: el cortafuegos lo descarta
ssh -J debian@<ip_bastion> debian@10.0.50.10     # entra a web saltando por el bastión
ssh root@<ip_bastion>                            # Permission denied

# Cortafuegos y fail2ban
ssh debian@<ip_bastion> sudo nft list table inet cortafuegos
ssh debian@<ip_bastion> sudo fail2ban-client status sshd
ssh -J debian@<ip_bastion> debian@10.0.50.20 "sudo journalctl -k | grep cortafuegos-entrada"
```

## Escalado horizontal de las webs con HAProxy

Tercera modificación: la aplicación la sirven varios servidores web iguales y
un balanceador HAProxy reparte la carga entre ellos.

* **Una sola variable**: `num_web` (`opentofu/variables.tf`, por defecto `2`,
  de 1 a 9). OpenTofu crea `web1` ... `webN` con IP seguidas en la red de datos
  a partir de `host_web_inicio` (`10.0.50.10`, `.11`...) y MAC fijas
  (`52:54:00:50:00:10`, `:11`...). El resto se ajusta solo a partir del
  inventario que genera:

  | Qué                     | Dónde                                   | Cómo se ajusta |
  |-------------------------|-----------------------------------------|----------------|
  | Inventario              | `opentofu/inventario.tftpl`             | una línea por web en `servidores_web` |
  | HAProxy                 | `roles/haproxy/templates/haproxy.cfg.j2` | un `server` por cada host de `servidores_web` |
  | Permisos de MariaDB     | `roles/bd/tasks/main.yaml`              | un usuario `guestbook@<ip>` por web; si se reducen las webs, se borran los que sobran |
  | Cortafuegos de `bd`     | `group_vars/servidores_bd.yaml`         | 3306 abierto solo a la lista `ips_web` |
  | Cortafuegos de las webs | `group_vars/servidores_web.yaml`        | 80 abierto solo al balanceador |

  `ips_web` e `ip_balanceador` (`group_vars/all/vars.yaml`) salen del inventario, no se escriben a mano.

* **HAProxy** (rol `haproxy`, máquina `balanceador`, 512 MiB): escucha en el
  puerto 80 de la red NAT y reparte en **round robin** hacia el puerto 80 de
  cada web por la red de datos. Cada 2 s pide `/` con `Host: www.fran.org`: tras
  2 fallos saca la web del reparto y tras 2 aciertos la vuelve a meter. Con
  `option redispatch`, una petición que falla al conectar con una web se
  reintenta en otra, así no llegan errores al cliente. Añade `X-Forwarded-For`
  y las webs registran esa IP en su log. La configuración se valida con
  `haproxy -c` antes de instalarse.
* **Cabecera `X-Servidor`**: cada web la añade con su nombre (`mod_headers`),
  así se ve qué web ha atendido cada petición.
* **Acceso**: la aplicación solo se publica en el balanceador. A las webs no se
  llega desde fuera, solo desde el balanceador (HTTP) y desde el bastión
  (SSH). La parte administrativa de HAProxy (página de estadísticas, puerto
  `8404`) solo escucha en la red de datos y el cortafuegos solo la abre al
  bastión: se ve con un túnel SSH a través de él.

Para cambiar el número de webs:

```bash
cd opentofu && tofu apply -var num_web=3
cd ../ansible && ansible-playbook site.yaml
```

Comprobaciones:

```bash
for i in 1 2 3 4; do curl -sI http://www.fran.org | grep X-Servidor; done   # alterna web1, web2...
curl -m 3 http://<ip_nat_web1>                                             # no responde: solo el balanceador llega a las webs

# Estadísticas de HAProxy a través del bastión: abre http://localhost:8404
ssh -N -L 8404:10.0.50.4:8404 debian@<ip_bastion>
```

## Estructura

```
opentofu/
├── provider.tf            # provider libvirt 0.8.3 y local
├── variables.tf           # imágenes, memoria, CPUs, clave SSH, redes e IP
├── network.tf             # p1-nat (NAT+DHCP) y p1-datos (muy aislada)
├── main.tf                # discos (clones ligeros), cloud-init y máquinas
├── output.tf              # IP de las máquinas y línea para /etc/hosts
├── inventario.tf          # genera ../ansible/hosts
├── inventario.tftpl
└── cloud-init/            # plantillas user-data y network-config
ansible/
├── ansible.cfg
├── site.yaml
├── requirements.yaml
├── group_vars/
│   ├── all/               # vars.yaml y vault.yaml (contraseñas cifradas)
│   ├── servidores_lxc/    # vars.yaml
│   └── bastion.yaml, balanceadores.yaml, servidores_web.yaml, servidores_bd.yaml
└── roles/
    ├── commons/           # actualiza el sistema y paquetes comunes
    ├── bd/                # MariaDB, base de datos, usuario y tablas
    ├── web/               # Apache + PHP, virtual host, cabecera X-Servidor y aplicación
    ├── haproxy/           # HAProxy en el balanceador: reparto entre las webs
    ├── lxc/               # LXC, red lxcbr0, contenedores y DNAT
    ├── lxc_postgres/      # PostgreSQL en el contenedor postgres
    ├── lxc_caddy/         # Caddy + PHP-FPM y tablón de notas en el contenedor caddy
    ├── ssh/               # SSH endurecido en todas las máquinas
    ├── bastion/           # fail2ban en el bastión
    └── cortafuegos/       # nftables con política de denegar por defecto
```

## Variables

* **OpenTofu** (`opentofu/variables.tf`): `imagen_debian`, `imagen_ubuntu`, `num_web`, `memoria_web`, `memoria_balanceador`, `memoria_bd`, `memoria_lxc`, `memoria_bastion`, `vcpu`, `clave_ssh`, `red_nat`, `red_datos`, `host_datos`, `host_web_inicio`. Se pueden cambiar con `-var` o un `terraform.tfvars`.
* **Ansible** (`ansible/group_vars/`): nombre de la base de datos, usuario y contraseña, nombre del virtual host (`www.fran.org`), DocumentRoot y versión de la aplicación. `ip_anfitrion` (el único que entra al bastión). Las contraseñas, cifradas en `all/vault.yaml`. En `servidores_lxc/vars.yaml`: red de los contenedores, imagen, IP y MAC de cada contenedor, puertos redirigidos y datos de la base de datos del tablón. Las IP de la red de datos se toman del inventario que genera OpenTofu.

## Idempotencia

* La aplicación se descarga fichero a fichero de un commit fijo del repositorio (`app_version`), así que `get_url` no vuelve a cambiar nada.
* `config.php` se genera con una plantilla.
* `schema.sql` solo se importa si la tabla `messages` no existe (se consulta antes con `SHOW TABLES`).
* En la máquina `lxc`, los contenedores solo se crean si no existe su rootfs, los paquetes solo se instalan si `dpkg -s` dice que faltan, y el usuario, la base de datos y la tabla de PostgreSQL se consultan antes de crearlos.
* El cortafuegos y la configuración de SSH se generan con plantillas, así que solo se recargan si cambian.
* La segunda ejecución de `ansible-playbook site.yaml` termina con `changed=0`.

## Comprobaciones

```bash
# Desde web1: la conexión funciona (se entra a través del bastión)
ssh -J debian@<ip_bastion> debian@10.0.50.10 "mariadb -h 10.0.50.20 -u guestbook -p guestbook -e 'SHOW TABLES;'"

# Desde bd (otra IP): se rechaza (Host 'bd-datos' is not allowed to connect)
ssh -J debian@<ip_bastion> ubuntu@10.0.50.20 "mariadb -h 10.0.50.20 -u guestbook -p guestbook -e 'SHOW TABLES;'"
```
