# magalu-runner-images

Imagens cloud do Ubuntu com Docker pré-instalado, para workers do [GitLab Runner](https://docs.gitlab.com/runner/) na [Magalu Cloud](https://magalu.cloud/), como os que o executor docker-autoscaler cria com o [fleeting-plugin-magalucloud](https://gitlab.com/codeinloop/fleeting-plugin-magalucloud).

Um worker criado a partir da imagem padrão do Ubuntu passa mais de um minuto no cloud-init instalando o Docker antes de pegar o primeiro job. Com esta imagem, o Docker já está lá.

[English](README.md)

## O que a imagem contém

- A imagem cloud oficial do Ubuntu 24.04 LTS (noble) para amd64, num serial fixo. O build confere a imagem com o `SHA256SUMS` assinado pelo Ubuntu, com a chave `D2EB 4462 6FDD C30B 513D 5BB7 1A5D 6C4C 7DB8 7C81`.
- O Docker Engine do arquivo do Ubuntu (`docker.io`) e o `pigz`, instalados a partir de um [snapshot datado do arquivo do Ubuntu](https://snapshot.ubuntu.com/). O `docker.service` fica habilitado. É só o Docker Engine, sem buildx nem Compose, o que basta para o executor docker-autoscaler.
- `/etc/cloud/cloud.cfg.d/90-docker-group.cfg`, que adiciona `docker` aos grupos do usuário padrão do cloud-init. O usuário `ubuntu` recebe os grupos padrão do Ubuntu (`adm`, `cdrom`, `dip`, `lxd`, `sudo`) mais `docker`, então roda `docker` sem `sudo`.
- Limpeza de template: o estado e os logs do cloud-init, o `/etc/machine-id`, as chaves SSH do host, os diretórios `.ssh`, os logs, o histórico do shell e o cache do apt são removidos com `cloud-init clean` e `virt-sysprep`. As fontes e listas de pacotes do apt são as da imagem base.

Nada mais muda. A imagem é um QCOW2 comprimido com tamanho virtual de 3,5 GiB; o cloud-init expande a partição raiz até o tamanho do disco no primeiro boot. Cada release informa o serial exato do Ubuntu e a versão do Docker.

## Downloads e versões

A [página de Releases](https://gitlab.com/codeinloop/magalu-runner-images/-/releases) lista todas as versões. Cada uma publica três arquivos no registro de pacotes público do projeto:

```text
https://gitlab.com/api/v4/projects/88115186/packages/generic/ubuntu-noble-docker/<tag>/<arquivo da imagem>
https://gitlab.com/api/v4/projects/88115186/packages/generic/ubuntu-noble-docker/<tag>/SHA256SUMS
https://gitlab.com/api/v4/projects/88115186/packages/generic/ubuntu-noble-docker/<tag>/SHA256SUMS.bundle
```

O arquivo da imagem se chama `noble-<serial do Ubuntu>-docker-<versão do Docker>.qcow2`, por exemplo `noble-20260926-docker-29.1.3.qcow2`. Para conferir um download:

```sh
sha256sum --check SHA256SUMS
cosign verify-blob --bundle SHA256SUMS.bundle \
  --certificate-identity "https://gitlab.com/codeinloop/magalu-runner-images//.gitlab-ci.yml@refs/tags/<tag>" \
  --certificate-oidc-issuer https://gitlab.com \
  SHA256SUMS
```

As versões são tags `vMAJOR.MINOR.PATCH`, e ninguém as cria à mão. O [semantic-release](https://semantic-release.org/) escolhe a próxima versão a partir dos [Conventional Commits](https://www.conventionalcommits.org/pt-br/v1.0.0/) que chegam à `main`:

- `feat` gera uma versão minor, por exemplo para um novo serial da base ou uma nova versão do Docker.
- `fix` ou `perf` gera uma versão patch, por exemplo para uma correção no build.
- Um revert feito com `git revert`, cuja mensagem diz `This reverts commit <sha>.`, gera uma versão patch.
- Uma mudança incompatível, marcada com `!` depois do tipo ou com um rodapé `BREAKING CHANGE:`, gera uma versão major, por exemplo para uma nova versão do Ubuntu ou uma mudança no que a imagem garante.
- Os outros tipos, como `docs`, `ci`, `test` ou `chore`, não geram release.

Só contam os commits que chegam à `main`. Um merge com squash deixa um único commit cuja mensagem é, por padrão, o título do merge request, então esse título também precisa ser um Conventional Commit.

A primeira release é a v1.0.0. Veja em [CI](#ci) como uma release é feita.

## Importar na Magalu Cloud

A Magalu Cloud só importa imagens customizadas a partir de uma URL pré-assinada do seu próprio Object Storage. Ela rejeita qualquer outra URL, inclusive a URL de download do GitLab, com `create_custom_image_url_error`. Por isso a imagem precisa passar por um bucket.

### Com o script

O `scripts/import-to-magalu.sh` faz a importação inteira:

```sh
scripts/import-to-magalu.sh --version v1.0.0 --bucket meu-bucket-privado
```

Ele:

1. baixa o `SHA256SUMS` e o bundle da assinatura da tag, e confere a assinatura quando o `cosign` está instalado;
2. se recusa a continuar se já existir uma imagem customizada com o mesmo nome, então nunca cria uma duplicata;
3. baixa a imagem e confere o SHA-256;
4. envia a imagem ao bucket em `ubuntu-noble-docker/<tag>/`;
5. cria uma URL GET pré-assinada válida por 12 horas, como recomenda o guia de importação da Magalu (`--url-expiry`, no máximo 24 horas). A URL nunca é impressa: ela chega ao mgc CLI por um arquivo que só o seu usuário lê (`--url %arquivo`), então não aparece na lista de processos, e o arquivo é apagado quando o script termina;
6. cria a imagem customizada (`linux`, `x86/64`, `unlicensed`, mínimo de 10 GB de disco, 1 GB de RAM e 1 vCPU) e espera por no máximo `--wait` minutos (60 por padrão). `pending`, `creating` e `importing` indicam que a importação ainda está em andamento. `active` é sucesso, e qualquer outro status encerra a importação como falha. Uma leitura de status que falha é repetida algumas vezes. Cada chamada ao mgc tem seu próprio limite de tempo, e o envio tem `--upload-timeout` minutos (60 por padrão);
7. apaga o objeto enviado quando a importação fica `active` ou falha, a menos que `--keep-object` seja usado. Se o script parar enquanto a importação ainda pode estar em andamento (a espera esgotou, o status não pôde ser lido, ou ele foi interrompido), o objeto fica no bucket e o script avisa, para a importação poder terminar; apague-o depois.

Por padrão o nome da imagem é o nome do arquivo com os pontos trocados por hífens, por exemplo `noble-20260926-docker-29-1-3`, porque nomes de imagem na Magalu só aceitam letras, dígitos, hífens e underscores. `--name`, `--region`, `--disk`, `--ram` e `--vcpu` mudam os padrões, e `--help` lista todas as opções.

Ele precisa de:

- o [mgc CLI](https://docs.magalu.cloud/docs/devops-tools/cli-mgc/overview) 0.44.0 ou mais novo, a primeira versão com os comandos de imagem customizada, logado no tenant, com uma chave de API do Object Storage;
- `curl`, `jq` e `sha256sum`, mais o `cosign` para conferir a assinatura;
- um bucket privado já existente.

O guia de importação da Magalu pede uma URL pré-assinada válida por pelo menos 12 horas, para que uma importação lenta não perca o acesso no meio. Essa validade não deixa a imagem exposta: o script apaga o objeto assim que a importação fica ativa ou falha, e a partir daí a URL não leva a nada. O objeto só fica no bucket quando o script para enquanto a importação ainda pode estar em andamento, para ela poder terminar; apague-o quando a imagem estiver ativa. Se uma importação falhar, apague a imagem customizada que falhou com `mgc virtual-machine images custom delete --id <id>` e rode o script de novo.

### Manualmente

Os mesmos passos com o mgc CLI:

```sh
version=v1.0.0
file=noble-20260926-docker-29.1.3.qcow2
base="https://gitlab.com/api/v4/projects/88115186/packages/generic/ubuntu-noble-docker/${version}"
curl -fLO "${base}/SHA256SUMS" -fLO "${base}/${file}"
sha256sum --check SHA256SUMS
mgc object-storage objects upload --src "${file}" --dst "meu-bucket-privado/${file}"
url="$(mgc object-storage objects presign --dst "meu-bucket-privado/${file}" --method GET --expires-in 12h -o json | jq -r .url)"
mgc virtual-machine images custom create \
  --name noble-20260926-docker-29-1-3 --url "${url}" \
  --platform linux --architecture x86/64 --license unlicensed \
  --version "${version}" \
  --requirements.disk 10 --requirements.ram 1 --requirements.vcpu 1
unset url
mgc virtual-machine images custom list --name noble-20260926-docker-29-1-3
```

Quando a imagem estiver `active`, apague o objeto com `mgc object-storage objects delete --dst "meu-bucket-privado/${file}"`, o que também torna a URL pré-assinada inútil.

A requisição que o CLI envia, `POST /v1/images/custom`, é assim:

```json
{
  "name": "noble-20260926-docker-29-1-3",
  "url": "<URL pré-assinada do Object Storage>",
  "platform": "linux",
  "architecture": "x86/64",
  "license": "unlicensed",
  "version": "v1.0.0",
  "description": "Ubuntu 24.04 with Docker, noble-20260926-docker-29.1.3.qcow2",
  "requirements": {"disk": 10, "ram": 1, "vcpu": 1}
}
```

`requirements.disk` e `requirements.ram` são em GB.

## Usar no runner

No `config.toml` do runner, aponte o plugin para a imagem importada:

```toml
[runners.autoscaler.plugin_config]
  image = "noble-20260926-docker-29-1-3"

[runners.autoscaler.connector_config]
  username = "ubuntu"
```

O README do plugin lista a questão em aberto sobre [imagens customizadas](https://gitlab.com/codeinloop/fleeting-plugin-magalucloud#known-limitations) nas limitações conhecidas.

O cloud-init dos workers (`user_data_file`) não precisa mais instalar o Docker. Remova o `apt-get update`, a instalação do `docker.io`, o `usermod -aG docker ubuntu` e o `systemctl enable --now docker`, e mantenha só o que for específico do seu runner. Se o seu cloud-init tiver uma lista `users:`, mantenha `default` nela, senão o cloud-init não cria o usuário `ubuntu` com os grupos dele.

## Gerar a imagem

O build roda no Ubuntu 24.04, como root, num contêiner ou VM descartável: o `scripts/ci-tools.sh` aponta as fontes do apt para o snapshot. Antes disso ele instala o `ca-certificates` na versão fixa `20240203` do pocket `noble` de lançamento, que nunca muda, para o apt poder acessar o snapshot por HTTPS; depois o snapshot o atualiza. Ele não precisa de KVM: o libguestfs e o qemu passam a usar emulação, que é mais lenta. Os valores fixados estão no `.gitlab-ci.yml`.

```sh
export APT_SNAPSHOT=20261012T000000Z UBUNTU_SERIAL=20260926 UBUNTU_KEY_FINGERPRINT=D2EB44626FDDC30B513D5BB71A5D6C4C7DB87C81
scripts/ci-tools.sh libguestfs-tools isc-dhcp-client linux-image-virtual qemu-utils qemu-system-x86 python3-yaml curl gnupg cloud-image-utils
scripts/fetch-base.sh
scripts/build.sh
scripts/boot-test.sh
```

A imagem e o `image.env`, que registra nome, tamanho, SHA-256, serial do Ubuntu e versão do Docker, ficam em `build/`.

## CI

- Os pipelines de merge request verificam os scripts (`shellcheck`) e o pipeline (`yamllint`). Eles geram a imagem e fazem o teste de boot só quando o `.gitlab-ci.yml`, o `guest/`, o `keys/` ou o `scripts/` mudam. O teste inicia a imagem no qemu com um seed NoCloud e espera o cloud-init. Depois confere que o cloud-init terminou sem erros, que o usuário `ubuntu` está no grupo `docker`, que `docker info` e `docker run` funcionam como `ubuntu` sem `sudo`, que as chaves SSH do host e o machine ID foram regenerados, e que a partição raiz cresceu.
- Os merge requests que alteram o `.gitlab-ci.yml`, o `.releaserc.json` ou o `ci/release/` também verificam a configuração do semantic-release, sem token.
- Um push na `main` roda só o job `semantic-release`. Ele lê os commits desde a última tag `vX.Y.Z` e para se nenhum deles pede uma release. Senão, faz push da próxima tag e cria a release no GitLab, com notas geradas a partir dos commits. Ele nunca faz commit na `main`.
- O pipeline dessa tag gera a imagem e faz o teste de boot, assina o `SHA256SUMS` sem chave com o cosign, publica os arquivos no registro de pacotes e confere que eles baixam sem credenciais. Depois o job `release` completa a release: renomeia a release para `vX.Y.Z: Ubuntu 24.04 <serial> with Docker <versão>`, acrescenta os detalhes da imagem às notas e adiciona os links dos três arquivos. Se a release não existe, por exemplo porque o semantic-release parou depois de enviar a tag, o job a cria, e essa release fica só com os detalhes da imagem, sem notas geradas a partir dos commits.
- O semantic-release cria a release assim que envia a tag, então a release não mostra arquivos enquanto o pipeline da tag ainda roda, e o `scripts/import-to-magalu.sh --version` falha para essa tag até o pipeline da tag publicar os arquivos. Se o pipeline da tag falhar, rode de novo os jobs que falharam (o job `release` pode ser repetido sem risco) ou corrija adiante com um commit `fix:`.
- Só o job `semantic-release` precisa de uma variável de CI/CD (veja [Configuração da release](#configuração-da-release)). Os outros jobs não precisam de variáveis nem segredos, e o CI nunca fala com a Magalu Cloud.

### Configuração da release

O job `semantic-release` precisa de uma variável de CI/CD chamada `GITLAB_TOKEN`, criada por um Maintainer:

- O valor é um token de acesso do GitLab com os escopos `api` e `write_repository`, para criar a release e enviar a tag: um personal access token de uma service account, ou um project access token. O usuário do token precisa do papel **Maintainer** neste projeto, porque só Maintainers podem criar as tags protegidas `v*`. A `main` continua protegida com "Allowed to push" em No one: o semantic-release envia só a tag, nunca a `main`.
- A variável é **Protected** (só pipelines de branches e tags protegidas a recebem), **Masked** e **Hidden**.
- O escopo de ambiente dela é `semantic-release`, para que só o job `semantic-release` a receba, e não todos os jobs dos pipelines de tag.
- Tokens de acesso expiram. Renove o token antes da data de expiração, senão o job `semantic-release` falha e nada é lançado.

A tag precisa ser enviada com esse token, e não com o job token do CI/CD: um push feito com o job token não inicia pipeline, e a release ficaria sem a imagem.

## Licença

Os scripts e documentos deste repositório estão sob a [Licença MIT](LICENSE). As imagens contêm software do Ubuntu e do Docker, cada um sob suas próprias licenças, listadas na imagem em `/usr/share/doc/*/copyright`.
