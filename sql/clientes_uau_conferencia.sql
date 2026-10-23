-- =============================================================================
-- Conferência da query sql/clientes_uau.sql contra a base antiga (BigQuery)
-- =============================================================================
-- Somente SELECT. Rodar no SSMS (UAU), bloco a bloco, ANTES de ligar o
-- Dataflow. Compara a reconstrução com a tabela estática
-- buriti_marketing_silver.dados_clientes_mkt (carga de 05/06/2026; venda mais
-- recente 27/05/2026). Todos os blocos cortam em Data <= 2026-05-27 para
-- comparar o mesmo período.
--
-- Referência da base antiga (vendas DISTINTAS, medidas em 23/10/2026):
--   total 150.987 vendas | 105.576 clientes
--   por prefixo: 65 = 7.475 | 67 = 24.312 | 68 = 77.909 | 69 = 41.291
--   por sexo: Masculino 77.426 | Feminino 51.188 | Pessoa jurídica 22.373
--   por finalidade: Não Informado 120.240 | INVESTIMENTO 17.645 |
--     MORADIA 12.882 | SEGUNDA RESIDÊNCIA 126 | ALUGUEL 94
--   por ano: 2003 664 | 2004 331 | 2005 161 | 2006 448 | 2007 685 |
--     2008 3.247 | 2009 5.568 | 2010 5.882 | 2011 8.599 | 2012 11.878 |
--     2013 7.775 | 2014 7.757 | 2015 7.016 | 2016 4.219 | 2017 6.319 |
--     2018 5.735 | 2019 5.182 | 2020 9.273 | 2021 8.652 | 2022 7.680 |
--     2023 11.013 | 2024 13.590 | 2025 13.347 | 2026 5.966
--
-- Diferença pequena é esperada: o status é o ATUAL (uma venda ativa em junho
-- e distratada depois sai do recorte de hoje).
-- =============================================================================


-- A. Hipótese do recorte: vendas por status no recorte 65/67/68/69 até
--    27/05/2026. Esperado: status 0 + 3 ≈ 151 mil. Se 0 + 1 + 3 ou só 0
--    ficar mais perto de 150.987, o recorte da query precisa mudar.
WITH U AS (
    SELECT Empresa_ven AS Empresa, Obra_Ven AS Obra, Num_Ven AS Num, Status_Ven AS Status, Data_Ven AS Data
    FROM Vendas
    WHERE LEFT(Obra_Ven, 2) IN ('65', '67', '68', '69')
    UNION
    SELECT Empresa_vrec, Obra_VRec, Num_VRec, Status_VRec, Data_VRec
    FROM VendasRecebidas
    WHERE LEFT(Obra_VRec, 2) IN ('65', '67', '68', '69')
)
SELECT Status, COUNT(DISTINCT CONCAT(Empresa, '-', Obra, '-', Num)) AS vendas
FROM U
WHERE Data < '2026-05-28'
GROUP BY Status
ORDER BY Status;


-- B. Venda nas duas tabelas com status divergente (a query dá prioridade a
--    Vendas). Esperado: zero ou residual.
SELECT v.Status_Ven, vr.Status_VRec, COUNT(*) AS vendas
FROM Vendas v
    INNER JOIN VendasRecebidas vr
        ON vr.Empresa_vrec = v.Empresa_ven
       AND vr.Obra_VRec = v.Obra_Ven
       AND vr.Num_VRec = v.Num_Ven
WHERE LEFT(v.Obra_Ven, 2) IN ('65', '67', '68', '69')
  AND v.Status_Ven <> vr.Status_VRec
GROUP BY v.Status_Ven, vr.Status_VRec;


-- C. Domínio de Tipo_pend e pessoas com mais de um endereço, entre os
--    clientes das vendas do recorte. Serve para confirmar o critério
--    "menor Tipo_pend" da query (ENDERECO_CLIENTE).
SELECT pe.Tipo_pend, COUNT(*) AS enderecos, COUNT(DISTINCT pe.CodPes_pend) AS pessoas
FROM PesEndereco pe
WHERE pe.CodPes_pend IN (
    SELECT Cliente_Ven FROM Vendas WHERE LEFT(Obra_Ven, 2) IN ('65', '67', '68', '69')
    UNION
    SELECT Cliente_VRec FROM VendasRecebidas WHERE LEFT(Obra_VRec, 2) IN ('65', '67', '68', '69')
)
GROUP BY pe.Tipo_pend
ORDER BY pe.Tipo_pend;


-- D. Origem da renda. Pessoas.RendaSalarial_PPes (dicionário do Vault) NÃO
--    existe no banco (erro 207, 23/10/2026). A renda da base antiga era texto
--    em faixas ("Abaixo de 9.999,99" / "9.999,99 Até 9.999,99") e repetia a
--    venda quando a pessoa tinha mais de uma — logo vem de uma tabela com
--    mais de um registro por pessoa (campo personalizado ou prospect).
--    Esta busca só lê metadados do banco (nenhum dado de cliente).
SELECT c.TABLE_NAME, c.COLUMN_NAME, c.DATA_TYPE, c.CHARACTER_MAXIMUM_LENGTH
FROM INFORMATION_SCHEMA.COLUMNS c
WHERE c.COLUMN_NAME LIKE '%Renda%'
   OR c.COLUMN_NAME LIKE '%[_]PPes'
   OR c.TABLE_NAME LIKE '%Personaliz%'
ORDER BY c.TABLE_NAME, c.COLUMN_NAME;


-- E. Depois de rodar a query principal, conferir o resultado contra a
--    referência do cabeçalho. Para isso, salvar o resultado da query
--    principal em uma tabela temporária: no SSMS, acrescente
--    "INTO #clientes" antes do "FROM ROTULOS r" do SELECT final de
--    sql/clientes_uau.sql, remova o ORDER BY e rode os SELECTs abaixo na
--    mesma sessão.
--
-- SELECT COUNT(*) AS linhas,
--        COUNT(DISTINCT CONCAT(empresa, '-', obra, '-', num_venda)) AS vendas,
--        COUNT(DISTINCT cod_cliente) AS clientes
-- FROM #clientes WHERE CONVERT(DATE, LEFT(data_venda, 10), 103) <= '2026-05-27';
--
-- SELECT ano_venda, COUNT(*) AS vendas FROM #clientes
-- WHERE CONVERT(DATE, LEFT(data_venda, 10), 103) <= '2026-05-27' GROUP BY ano_venda ORDER BY ano_venda;
--
-- SELECT sexo, COUNT(*) AS vendas FROM #clientes
-- WHERE CONVERT(DATE, LEFT(data_venda, 10), 103) <= '2026-05-27' GROUP BY sexo ORDER BY vendas DESC;
--
-- SELECT finalidade, COUNT(*) AS vendas FROM #clientes
-- WHERE CONVERT(DATE, LEFT(data_venda, 10), 103) <= '2026-05-27' GROUP BY finalidade ORDER BY vendas DESC;
