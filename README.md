# Pharolite

App nativo para a barra do Mac que mostra quem está consumindo CPU, memória, disco e rede, quais arquivos cada app mantém abertos e quais navegadores estão velhos ou pesados.

## Instalar

```bash
./build.sh && cp -R build/Pharolite.app ~/Applications/ && open ~/Applications/Pharolite.app
```

Precisa do macOS 14 ou mais novo e das Command Line Tools da Apple. Não há dependência externa.

## Cor na barra

| Cor | CPU total (média de ~15 s) | Memória (pressão medida pelo macOS) | Disco livre |
|---|---|---|---|
| Verde | abaixo de 60% | normal | 10% ou mais |
| Amarelo | 60% ou mais | atenção | menos de 10% |
| Vermelho | 85% ou mais | crítica | menos de 5% |

Vale o pior dos três. Em Ajustes (engrenagem do painel) dá para desligar a cor: o ícone fica neutro e nada roda com o painel fechado.

Os limites, inclusive os de cada app e os de idade dos navegadores, ficam em `Limits`, em `Sources/System.swift`.

## Aba IA

Mostra o Claude Desktop, cada sessão do Claude Code (somando servidores MCP, terminais e builds que ela abriu) e outros apps de IA conhecidos. Só é calculada com a aba aberta. O nome e o estado da sessão vêm de `~/.claude/sessions`, um registro não documentado do Claude Code; se ele mudar, aparece a pasta de trabalho no lugar.

## Limitações

- IA aberta numa aba do navegador entra na conta do navegador: o macOS não separa por site.

- O macOS não informa disco e arquivos abertos de processos do sistema sem senha de administrador, e o Pharolite não pede. A memória deles é aproximada.
- A rede por app só é medida com a aba Rede aberta.
- Sem consultar a internet, a idade do navegador vem da data em que o fabricante assinou a versão instalada. O botão "Comparar com a versão atual" consulta o Google e a Mozilla, só para Chrome e Firefox.
- Para somar abas ao Safari e máquinas virtuais ao app dono, usa uma função não documentada do macOS. Se a Apple a remover, esses processos aparecem separados.
- A assinatura é local (ad hoc). Para distribuir a outras pessoas é preciso assinar e notarizar com uma conta Apple Developer.

## Privacidade

Nada sai da máquina, exceto a consulta de versões acima, e só quando você clica. O Pharolite lê o caminho dos arquivos abertos, nunca o conteúdo. Só encerra processos do seu usuário, sempre com confirmação.

## Conferência

`./build.sh dev` gera `build/pharolite-dev`: `--snapshot` imprime os números, `--render PASTA` salva as telas e `--panel PASTA` mede o consumo com o painel aberto e fechado.

## Autor

Bruno Paixao · [github.com/BrunoAzionGit](https://github.com/BrunoAzionGit)

## Licença

[MIT](LICENSE)
