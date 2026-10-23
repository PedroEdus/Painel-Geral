-- =============================================================================
-- Base de Clientes (Marketing) — página "Análise de Clientes" do Painel Geral
-- =============================================================================
-- Fonte: UAU (SQL Server). Executada diariamente pelo Dataflow do Fabric, que
-- grava o resultado em CSV no OneLake. O painel lê esse CSV
-- (sources/clientes.py). Substitui a tabela estática do BigQuery
-- buriti_marketing_silver.dados_clientes_mkt (upload único de 05/06/2026, sem
-- SQL de origem registrado). Esta query foi RECONSTRUÍDA a partir do Vault e
-- do perfil daquela tabela — ver sql/clientes_uau_conferencia.sql.
--
-- Layout: as MESMAS 31 colunas da tabela do BigQuery, na mesma ordem, com os
-- mesmos nomes, formatos e rótulos (ex.: data "dd/mm/aaaa 00:00", sexo
-- "Sexo Masculino", CEP numérico). Base de relacionamento para usuários
-- internos: contém dados pessoais (nome, nascimento, CEP, renda) — o acesso
-- ao CSV no OneLake deve ficar restrito a quem usa o painel.
--
-- Granularidade: 1 linha por venda (Empresa, Obra, Num_Ven). A base antiga
-- tinha 64 vendas repetidas (121 linhas a mais) pela renda do cliente; aqui
-- cada venda aparece uma vez.
--
-- Recorte (hipótese reconstruída, conferir com a bateria de conferência):
--   • Obras com prefixo 65/67/68/69 (padrão "Filtro de obras por prefixo
--     65-69" do Vault). A base antiga só tinha esses prefixos.
--   • Venda ativa (status 0) ou quitada (status 3). Canceladas (status 1:
--     distrato ou cessão) ficam fora. No recorte 65-69, 0 + 3 ≈ 154 mil em
--     08/09/2026, compatível com as 151 mil linhas da base de 05/06/2026.
--   • União Vendas + VendasRecebidas: 98% das vendas estão nas duas tabelas;
--     quando está nas duas, vale a linha de Vendas (cadastro ativo).
-- =============================================================================

WITH VENDAS_FONTE AS (
    SELECT
        v.Empresa_ven   AS Empresa,
        v.Obra_Ven      AS Obra,
        v.Num_Ven       AS Num_venda,
        v.Data_Ven      AS Data_venda,
        v.Cliente_Ven   AS Cliente,
        v.Vendedor_Ven  AS Vendedor,
        v.CodDvg_Ven    AS Cod_divulgacao,
        v.NumFin_Ven    AS Num_finalidade,
        1               AS Prioridade
    FROM Vendas v
    WHERE v.Status_Ven = 0
      AND LEFT(v.Obra_Ven, 2) IN ('65', '67', '68', '69')

    UNION ALL

    SELECT
        vr.Empresa_vrec,
        vr.Obra_VRec,
        vr.Num_VRec,
        vr.Data_VRec,
        vr.Cliente_VRec,
        vr.Vendedor_VRec,
        vr.CodDvg_Vrec,
        vr.NumFin_Vrec,
        2
    FROM VendasRecebidas vr
    WHERE vr.Status_VRec IN (0, 3)
      AND LEFT(vr.Obra_VRec, 2) IN ('65', '67', '68', '69')
),
VENDAS AS (
    -- 1 linha por venda: Vendas tem prioridade sobre VendasRecebidas
    SELECT *
    FROM (
        SELECT
            vf.*,
            ROW_NUMBER() OVER (
                PARTITION BY vf.Empresa, vf.Obra, vf.Num_venda
                ORDER BY vf.Prioridade
            ) AS rn
        FROM VENDAS_FONTE vf
    ) x
    WHERE x.rn = 1
),
ENDERECO_CLIENTE AS (
    -- PesEndereco tem chave (pessoa, tipo): pode haver mais de um endereço.
    -- Fica 1 por pessoa, o de menor Tipo_pend. PENDENTE: confirmar o domínio
    -- de Tipo_pend (residencial x comercial) — bloco C da conferência.
    SELECT
        x.CodPes_pend,
        x.Cidade_cli,
        x.Bairro_cli,
        x.Cep_cli
    FROM (
        SELECT
            pe.CodPes_pend,
            COALESCE(NULLIF(pe.Cidade_pend, ''), c.Desc_cid) AS Cidade_cli,
            NULLIF(pe.Bairro_pend, '') AS Bairro_cli,
            pe.CEP_pend AS Cep_cli,
            ROW_NUMBER() OVER (PARTITION BY pe.CodPes_pend ORDER BY pe.Tipo_pend) AS rn
        FROM PesEndereco pe
            LEFT JOIN Cidades c
                ON c.Num_cid = pe.NumCid_pend
    ) x
    WHERE x.rn = 1
),
BASE AS (
    SELECT
        vd.Empresa,
        vd.Obra,
        vd.Num_venda,
        vd.Data_venda,
        vd.Cliente,
        vd.Vendedor,
        p.nome_pes                  AS Nome_cliente,
        p.dtnasc_pes                AS Data_nasc,
        -- PENDENTE: origem da renda. Pessoas.RendaSalarial_PPes (dicionário)
        -- não existe no banco (erro 207, 23/10/2026). Até achar a tabela
        -- (bloco D da conferência), sai "Não Informada" para todos.
        CAST(NULL AS VARCHAR(100))  AS Renda,
        pf.sexo_pf,
        pf.estciv_pf,
        -- Idade em anos completos na data da execução
        DATEDIFF(YEAR, p.dtnasc_pes, GETDATE()) -
            CASE
                WHEN MONTH(p.dtnasc_pes) > MONTH(GETDATE())
                  OR (MONTH(p.dtnasc_pes) = MONTH(GETDATE()) AND DAY(p.dtnasc_pes) > DAY(GETDATE()))
                THEN 1
                ELSE 0
            END AS Idade,
        e.Desc_emp                  AS Desc_empresa,
        o.descr_obr                 AS Descr_obra,
        UPPER(LTRIM(RTRIM(o.cid_obr))) AS Cidade_obra,
        pv.nome_pes                 AS Nome_vendedor,
        gi.Descricao_grau           AS Grau_instrucao,
        pr.Descr_pro                AS Profissao,
        dv.Descr_dvg                AS Divulgacao,
        fi.Descr_fin                AS Finalidade,
        ec.Cidade_cli,
        ec.Bairro_cli,
        ec.Cep_cli
    FROM VENDAS vd
        LEFT JOIN Empresas e
            ON e.Codigo_emp = vd.Empresa
        LEFT JOIN Obras o
            ON o.Empresa_obr = vd.Empresa
           AND o.cod_obr = vd.Obra
        LEFT JOIN Pessoas p
            ON p.cod_pes = vd.Cliente
        LEFT JOIN PesFis pf
            ON pf.cod_pf = vd.Cliente
        LEFT JOIN Pessoas pv
            ON pv.cod_pes = vd.Vendedor
        LEFT JOIN GrauInstrucao gi
            ON gi.Codigo_grau = pf.CodGrau_pf
        LEFT JOIN Profissao pr
            ON pr.Num_pro = pf.NumPro_pf
        LEFT JOIN Divulgacao dv
            ON dv.Cod_dvg = vd.Cod_divulgacao
        LEFT JOIN Finalidade fi
            ON fi.Num_fin = vd.Num_finalidade
        LEFT JOIN ENDERECO_CLIENTE ec
            ON ec.CodPes_pend = vd.Cliente
),
ROTULOS AS (
    SELECT
        b.*,
        COALESCE(NULLIF(b.Divulgacao, ''), 'Não Informado') AS Divulgacao_rot,
        COALESCE(NULLIF(b.Finalidade, ''), 'Não Informado') AS Finalidade_rot
    FROM BASE b
)
SELECT
    1                                       AS contador,
    r.Cidade_obra                           AS cidade_obra,
    r.Empresa                               AS empresa,
    r.Num_venda                             AS num_venda,
    r.Desc_empresa                          AS desc_empresa,
    r.Obra                                  AS obra,
    r.Descr_obra                            AS descr_obra,
    CONVERT(VARCHAR(10), r.Data_venda, 103) + ' 00:00' AS data_venda,   -- dd/mm/aaaa 00:00
    DAY(r.Data_venda)                       AS dia_venda,
    MONTH(r.Data_venda)                     AS mes_venda,
    YEAR(r.Data_venda)                      AS ano_venda,
    -- 01/01/1900 foi segunda-feira; independe do SET DATEFIRST do servidor
    CASE DATEDIFF(DAY, '19000101', r.Data_venda) % 7
        WHEN 0 THEN 'Segunda-feira'
        WHEN 1 THEN 'Terça-feira'
        WHEN 2 THEN 'Quarta-feira'
        WHEN 3 THEN 'Quinta-feira'
        WHEN 4 THEN 'Sexta-feira'
        WHEN 5 THEN 'Sábado'
        WHEN 6 THEN 'Domingo'
    END                                     AS dia_semana_venda,
    r.Cliente                               AS cod_cliente,
    r.Nome_cliente                          AS nome_cli,
    r.Cidade_cli                            AS cidade_cli,
    r.Bairro_cli                            AS bairro_cli,
    -- CEP numérico, como na base antiga (perde o zero à esquerda)
    TRY_CAST(REPLACE(REPLACE(REPLACE(r.Cep_cli, '-', ''), '.', ''), ' ', '') AS INT) AS cep_cliente,
    CONVERT(VARCHAR(10), r.Data_nasc, 103) + ' 00:00' AS data_nasc_cli,
    r.Idade                                 AS idade,
    CASE
        WHEN r.Idade IS NULL THEN 'Não Informado'
        WHEN r.Idade BETWEEN 0  AND 10  THEN 'De 0 a 10 anos'
        WHEN r.Idade BETWEEN 11 AND 20  THEN 'De 11 a 20 anos'
        WHEN r.Idade BETWEEN 21 AND 30  THEN 'De 21 a 30 anos'
        WHEN r.Idade BETWEEN 31 AND 40  THEN 'De 31 a 40 anos'
        WHEN r.Idade BETWEEN 41 AND 50  THEN 'De 41 a 50 anos'
        WHEN r.Idade BETWEEN 51 AND 60  THEN 'De 51 a 60 anos'
        WHEN r.Idade BETWEEN 61 AND 70  THEN 'De 61 a 70 anos'
        WHEN r.Idade BETWEEN 71 AND 80  THEN 'De 71 a 80 anos'
        WHEN r.Idade BETWEEN 81 AND 90  THEN 'De 81 a 90 anos'
        WHEN r.Idade BETWEEN 91 AND 100 THEN 'De 91 a 100 anos'
        ELSE 'De 101 a --'   -- inclui datas inválidas (1753, futuras), como na base antiga
    END                                     AS faixa_etaria,
    CASE r.estciv_pf
        WHEN 0 THEN 'Separado'
        WHEN 1 THEN 'Solteiro'
        WHEN 2 THEN 'Casado'
        WHEN 3 THEN 'Desquitado'
        WHEN 4 THEN 'Viúvo'
        WHEN 5 THEN 'Divorciado'
        ELSE 'Outros'        -- 6 = Outros; sem cadastro também (base antiga)
    END                                     AS estado_civil,
    r.Vendedor                              AS vendedor_ven,
    r.Nome_vendedor                         AS nome_ven,
    -- Sem sexo cadastrado (inclusive PF) cai em "Pessoa jurídica", como na base antiga
    CASE r.sexo_pf
        WHEN 0 THEN 'Sexo Masculino'
        WHEN 1 THEN 'Sexo Feminino'
        ELSE 'Pessoa jurídica'
    END                                     AS sexo,
    COALESCE(NULLIF(LTRIM(RTRIM(r.Renda)), ''), 'Não Informada')         AS renda_cliente,
    COALESCE(NULLIF(LTRIM(RTRIM(r.Grau_instrucao)), ''), 'Não Informado') AS grau_instrucao,
    NULLIF(r.Profissao, '')                 AS profissao_cliente,
    r.Divulgacao_rot                        AS divulgacao,
    r.Finalidade_rot                        AS finalidade,
    CONCAT(r.Empresa, '-', r.Obra, '-', r.Divulgacao_rot) AS chave_divulgacao,
    CONCAT(r.Empresa, '-', r.Obra, '-', r.Finalidade_rot) AS chave_finalidade
FROM ROTULOS r
ORDER BY
    r.Empresa,
    r.Obra,
    r.Num_venda;
