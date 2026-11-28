# Aero MC — Loja + Painel admin

Arquivos do pacote:

| Arquivo | Para que serve |
|---|---|
| `index.html` | A loja (o que os jogadores veem) |
| `admin.html` | O painel admin (só você, com login) |
| `supabase.sql` | Cria o banco de dados da loja no Supabase |
| `config.js` | Onde você cola os dados de conexão do Supabase |
| `logo.jpg`, `qr.js`, `vendor/` | Imagem e bibliotecas usadas pelas páginas |

Sem o `config.js` preenchido, a loja abre normalmente com os dados de exemplo, mas **os pedidos não são salvos**. Siga os passos abaixo para deixar tudo funcionando.

---

## Passo 1 — Criar o banco no Supabase (grátis)

1. Entre em **https://supabase.com** e crie uma conta (pode usar o GitHub).
2. Clique em **New project**.
   - Name: `aeromc`
   - Database Password: crie uma senha forte e guarde.
   - Region: **South America (São Paulo)**.
3. Espere o projeto ficar pronto (1 a 2 minutos).
4. No menu da esquerda, abra **SQL Editor** → **New query**.
5. Abra o arquivo `supabase.sql`, copie **tudo**, cole no editor e clique em **Run**.
   Deve aparecer *"Success. No rows returned"*.

## Passo 2 — Criar o seu login de administrador

1. Menu da esquerda → **Authentication** → **Users** → **Add user** → **Create new user**.
2. Coloque seu e-mail e uma senha. Marque **Auto Confirm User**. Clique em **Create user**.
3. Volte em **SQL Editor** → **New query**, cole isto **trocando pelo seu e-mail** e clique em **Run**:

```sql
insert into public.admins (user_id)
select id from auth.users where email = 'seu-email@exemplo.com';
```

4. **Importante:** bloqueie cadastros de estranhos.
   **Authentication** → **Sign In / Providers** → **Email** → desligue **Allow new users to sign up** → **Save**.

## Passo 3 — Ligar o site ao banco

1. No Supabase: **Project Settings** (engrenagem) → **API** (ou **Data API**).
2. Copie o **Project URL** e a chave pública: **Publishable key** (começa com `sb_publishable_`) ou, em projetos antigos, a **anon public**.
3. Abra o `config.js` e cole assim:

```js
window.AERO_CONFIG = {
  supabaseUrl: 'https://abcdefgh.supabase.co',
  supabaseKey: 'eyJhbGciOi...a-chave-anon-inteira...'
};
```

> A chave pública (publishable / anon) pode ficar no site.
> **Nunca** coloque a **Secret key** nem a **service_role** em nenhum arquivo do site.

## Passo 4 — Colocar no ar (GitHub Pages, grátis)

No terminal do Linux Mint, dentro da pasta do projeto (troque `SEU_USUARIO`):

```bash
cd ~/Downloads/AeroMC-Loja
git init
git add .
git commit -m "Loja Aero MC"
git branch -M main
git remote add origin https://github.com/SEU_USUARIO/aeromc-loja.git
git push -u origin main
```

Antes, crie o repositório vazio `aeromc-loja` em **github.com/new** (pode ser público; não há senha nenhuma nos arquivos).

Depois, no GitHub: repositório → **Settings** → **Pages** → **Source: Deploy from a branch** → **Branch: main / (root)** → **Save**.
Em 1 ou 2 minutos o site fica em:

- Loja: `https://SEU_USUARIO.github.io/aeromc-loja/`
- Painel: `https://SEU_USUARIO.github.io/aeromc-loja/admin.html`

Para atualizar o site depois de mudar um arquivo:

```bash
git add . && git commit -m "atualização" && git push
```

## Passo 5 — Configurar a loja pelo painel

Entre no `admin.html` com seu e-mail e senha e vá em **Configurações**:

- **Chave Pix**, **nome do recebedor** (igual ao do banco) e **cidade**
- **IP do servidor**, **jogadores online** e **link de convite do Discord**
- **Meta do mês** e recompensas, **promoção** e data de fim

Em **Produtos** e **Cupons** você cria, edita, esconde e exclui itens.

---

## Como funciona no dia a dia

1. O jogador monta o carrinho, preenche nome, nick e Discord e clica em **Pagar com Pix**.
2. O pedido aparece no painel como **Pendente**, com um código (ex.: `AEROK7P2QA`).
   O preço é calculado **pelo banco**, então ninguém consegue mudar o valor pelo navegador.
3. O jogador paga e manda o comprovante no ticket do Discord.
4. Você confere no **app do seu banco** se entrou o Pix com o **valor** e o **código do pedido** e clica em **Marcar pago**.
   A meta do mês e o Top compradores se atualizam sozinhos.
5. Entregou no jogo? Clique em **Marcar entregue**.

**Cancelar** um pedido tira ele da meta e do ranking e libera o uso do cupom.

## Cuidados

- **Só marque como pago depois de ver o dinheiro na sua conta.** Comprovante pode ser falso.
- O Supabase grátis **pausa o projeto depois de 7 dias sem nenhum acesso**. Se a loja parar de carregar, entre em supabase.com e clique em **Restore project**.
- Esqueceu a senha do painel? Supabase → Authentication → Users → seu usuário → **Send password recovery** (ou crie outro usuário e repita o Passo 2).
