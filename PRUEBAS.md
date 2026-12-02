# Informe de pruebas

Aquí están las pruebas de mis tres modificaciones. La máquina `lxc` con
contenedores, el bastionado y las webs escaladas con HAProxy.

## Modificación 1: máquina lxc con Caddy y PostgreSQL en contenedores

La idea es ver que el tablón de notas funciona con Caddy metido en un
contenedor y PostgreSQL en otro, y que a la base de datos solo puede entrar
el contenedor de Caddy.

### 1.1. La aplicación de caddy se conecta a PostgreSQL

* Qué compruebo: que la página carga y que dice que está conectada a la base de datos del otro contenedor.
* Dónde: en mi equipo
* Orden:

  ```
  curl -s -o /dev/null -w "%{http_code}\n" http://$IP_LXC
  curl -s http://$IP_LXC | grep -oE 'contenedor <strong>[a-z]+|PostgreSQL [^<]* conectado'
  ```

* Resultado esperado:
  * El primer curl devuelve `200`.
  * El segundo saca `contenedor <strong>caddy` y debajo
    `PostgreSQL 17.x (Debian 17.x-...) en 10.0.3.20: conectado`.

  La petición llega al puerto 80 de la máquina `lxc`, de ahí pasa al
  contenedor `caddy` (10.0.3.10) y este tira de la base de datos del
  contenedor `postgres` (10.0.3.20).

### 1.2. A la base de datos no se puede entrar si no es desde caddy

* Qué compruebo: que PostgreSQL no se ve desde fuera y que ni desde dentro de la propia máquina te deja entrar si no vienes de caddy.
* Dónde: en mi equipo, en el directorio `ansible/`
* Orden:

  ```
  nc -zv -w 3 $IP_LXC 5432
  ansible lxc -b -a "lxc-attach -n postgres -- psql -h 10.0.3.20 -U notas -d notas -c 'SELECT 1'"
  ```

* Resultado esperado:
  * El `nc` acaba en `Connection timed out` (o `timed out`). Desde fuera no hay PostgreSQL.
  * Ansible sale en rojo con `lxc | FAILED | rc=2` y aparece
    `FATAL:  no pg_hba.conf entry for host "10.0.3.20", user "notas", database "notas"`.
    O sea, el usuario `notas` solo puede conectarse desde caddy (10.0.3.10) y
    desde cualquier otro sitio lo echa.

## Modificación 2: bastionado (bastión SSH, SSH endurecido, cortafuegos y Vault)

Aquí quiero enseñar que por SSH solo se entra pasando por el bastión y con
clave, y que si alguien se cuela en una máquina no puede ir saltando a
servicios que no le tocan, como la base de datos.

### 2.1. Por SSH solo se entra por el bastión, con clave y sin root

* Qué compruebo: que a una web no se puede entrar directamente, que pasando por el bastión sí, y que root y las contraseñas no valen.
* Dónde: en mi equipo, en el directorio `ansible/`
* Orden:

  ```
  ssh $SSHOPT debian@$IP_WEB1 hostname
  ssh $SSHOPT -o ProxyCommand="ssh $SSHOPT -W %h:%p debian@$IP_BASTION" debian@10.0.50.10 hostname
  ssh $SSHOPT root@$IP_BASTION hostname
  ssh $SSHOPT -o PubkeyAuthentication=no debian@$IP_BASTION hostname
  ```

* Resultado esperado, en orden:
  1. `ssh: connect to host 192.168.140.x port 22: Connection timed out`. A `web1` directamente no entro.
  2. `web1`. Pasando por el bastión entro sin problema.
  3. `root@192.168.140.x: Permission denied (publickey).` Con root no.
  4. `debian@192.168.140.x: Permission denied (publickey).` Sin la clave ni siquiera pide contraseña.

### 2.2. Si se cuelan en una máquina, no llegan a la base de datos

* Qué compruebo: que al puerto de MariaDB solo llegan las webs, y que si lo intenta otra máquina el cortafuegos lo corta y lo apunta en el log.
* Dónde: en mi equipo, en el directorio `ansible/`
* Orden:

  ```
  ansible web1,lxc -b -m shell -a "timeout 3 bash -c '</dev/tcp/10.0.50.20/3306' && echo ABIERTO || echo CERRADO"
  ansible bd -b -m shell -a "journalctl -k -g 'cortafuegos-entrada' --since '-5min' | grep 'DPT=3306' | tail -1"
  ```

* Resultado esperado:
  * `web1 | CHANGED | rc=0 >> ABIERTO` y `lxc | CHANGED | rc=0 >> CERRADO`.
    La máquina `lxc` está en la misma red que `bd` y aun así no llega.
  * En `bd` sale una línea del kernel con `cortafuegos-entrada:`,
    `SRC=10.0.50.30` y `DPT=3306`. Es el intento de `lxc`, que el cortafuegos
    ha tirado y ha dejado apuntado.

## Modificación 3: escalado horizontal de las webs con HAProxy

Con la variable `num_web` decido cuántas webs se montan (por defecto 2) y
HAProxy reparte las visitas entre ellas. A las webs no se puede entrar
directamente, solo a través del balanceador. Y lo importante, si se cae una
web la página sigue funcionando.

En el `/etc/hosts` de mi equipo `www.fran.org` tiene que apuntar a la IP del
balanceador. La línea la saco con `tofu -chdir=opentofu output etc_hosts` y es
lo mismo que hay que hacer en la prueba común para abrir la aplicación.

### 3.1. HAProxy reparte entre las webs y a ellas solo se llega por él

* Qué compruebo: que cada petición la atiende una web distinta y que si voy a una web directamente no me contesta.
* Dónde: en mi equipo
* Orden:

  ```
  for i in 1 2 3 4; do curl -sI http://www.fran.org | grep -E "^HTTP|X-Servidor"; done
  curl -s -m 3 -o /dev/null -w "%{http_code}\n" http://$IP_WEB1
  ```

* Resultado esperado:
  * Las cuatro respuestas son `HTTP/1.1 200 OK` y la cabecera va cambiando
    entre `X-Servidor: web1` y `X-Servidor: web2`, una y una (dos de cada).
  * La petición directa a `web1` devuelve `000`, no contesta. Las webs solo
    aceptan HTTP que venga del balanceador.

### 3.2. Si se cae una web, la página sigue

* Qué compruebo: que apagando Apache en `web2` la aplicación sigue respondiendo sin errores.
* Dónde: en mi equipo, en el directorio `ansible/`
* Orden:

  ```
  ansible web2 -b -a "systemctl stop apache2"
  for i in 1 2 3 4; do curl -sI http://www.fran.org | grep -E "^HTTP|X-Servidor"; done
  ansible web2 -b -a "systemctl start apache2"
  ```

* Resultado esperado: con `web2` apagada, las cuatro respuestas son
  `HTTP/1.1 200 OK` y todas con `X-Servidor: web1`. No sale ningún `502` ni
  `503`. La última orden vuelve a encender `web2`.
