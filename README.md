# KDu9 — GitHub

**Descrição:** Painel gráfico (Bash + YAD) para criar pastas, enviar arquivos e criar repositórios no GitHub sem decorar comandos.

Painel gráfico (Bash + YAD) para organizar o GitHub sem decorar comandos:

- Lista os repositórios da conta;
- Cria pasta dentro de um repositório (com `.gitkeep`);
- Envia um ou vários arquivos para uma pasta;
- Cria repositório novo;
- Mostra o que já existe numa pasta.

## Como usar
```bash
bash kdu9-github.sh
```
ou pelo atalho de menu **KDu9 — GitHub**.

## Token
- O token **não fica salvo no disco** por padrão: fica só na memória da sessão.
- Para salvar no computador (só se for sua máquina): `export KDU9_GITHUB_ALLOW_SAVE=1`.
- Ou use um token pré-definido: `export KDU9_GITHUB_TOKEN=<seu_token>`.
- Página de criação de token: https://github.com/settings/tokens

## Requisitos
- `bash`, `yad`, `curl`, `jq`.

## Licença
GPL-3.0 (veja `LICENSE`).
