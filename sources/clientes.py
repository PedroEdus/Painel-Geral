import io
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo

import pandas as pd
import streamlit as st
from core.onelake import baixar_csvs, config

# CSV gerado diariamente pelo Dataflow do Fabric a partir do UAU
# (sql/clientes_uau.sql, Dataflow df_ext_uau_excel) e gravado no OneLake.
# Configuração (secrets ou .env); só os AZURE_* são obrigatórios:
#   AZURE_TENANT_ID / AZURE_CLIENT_ID / AZURE_CLIENT_SECRET  service principal
#   CLIENTES_ONELAKE_WORKSPACE  workspace do Fabric (padrão FB_Financeiro)
#   CLIENTES_ONELAKE_CAMINHO    arquivo .csv ou pasta, relativo ao workspace
#                               (padrão fluxo_excel.Lakehouse/Files/Demografico.csv)
#   CLIENTES_HORA_ATUALIZACAO   "HH:MM" (Brasília) em que o CSV novo já está gravado
#   CLIENTES_CSV_SEP / CLIENTES_CSV_ENCODING  formato do arquivo
#   CLIENTES_CSV_LOCAL          (só dev) CSV local; se preenchido, ignora o OneLake
_TZ = ZoneInfo("America/Sao_Paulo")

# Mesmo layout (31 colunas) da antiga tabela do BigQuery dados_clientes_mkt
_NUMERICAS = ['contador', 'empresa', 'num_venda', 'obra', 'dia_venda', 'mes_venda', 'ano_venda',
              'cod_cliente', 'cep_cliente', 'idade', 'vendedor_ven']

# Rótulos amigáveis por valor EXATO. A base antiga (BigQuery) vinha com
# acentos corrompidos e era corrigida por replace de substring; com o CSV em
# UTF-8 isso quebraria valores limpos (ex.: "MARABÁ" → "MarabáÁ").
_ROTULOS = {
    'Pessoa jurídica': 'Pessoa Jurídica',
    # Cidade cadastrada sem acento em parte das obras/endereços do UAU
    'SAO MIGUEL DOS CAMPOS': 'SÃO MIGUEL DOS CAMPOS',
    'Ensino Médio completo': 'Ensino Médio Completo',
    'Ensino Médio incompleto': 'Ensino Médio Incompleto',
    'Educação Superior completa.': 'Superior Completo',
    'Educação Superior incompleta.': 'Superior Incompleto',
    'Da 5ª à 8ª série do Ensino Fundamental': 'Fundamental II (5ª a 8ª)',
    'Até 4ª série incompleta do Ensino Fundamental': 'Fundamental I Incompleto',
    '4ª série completa do Ensino Fundamental': 'Fundamental I Completo',
    'Mestrado Completo': 'Mestrado',
    'Doutorado Completo': 'Doutorado',
    'PROSPECÇÃO CORRETOR': 'Prospecção Corretor',
    'INDICAÇÃO': 'Indicação',
    'BURITI FACEBOOK': 'Facebook Ads',
    'BURITI GOOGLE': 'Google Ads',
    'MÍDIA OUTDOOR': 'Mídia Outdoor',
    'MATERIAL IMPRESSO - PANFLETAGEM': 'Panfletagem',
    'BURITI WHATSAPP': 'WhatsApp',
    'ESPONTÂNEO - STANDE DE VENDAS': 'Stand de Vendas (Espontâneo)',
    'MÍDIA DO CORRETOR': 'Mídia do Corretor',
    'JORNAL  DO TOCANTINS (CLASSIFICADOS)': 'Jornal do Tocantins',
}


def fix_text_values(val):
    """Rótulo amigável (grau de instrução, divulgação); demais valores passam inalterados."""
    if not isinstance(val, str):
        return val
    return _ROTULOS.get(val.strip(), val)


def _janela_atual() -> str:
    """Último horário de atualização do CSV (Brasília) já ocorrido."""
    hora, minuto = (int(x) for x in config("CLIENTES_HORA_ATUALIZACAO", "08:30").split(":"))
    agora = datetime.now(_TZ)
    corte = agora.replace(hour=hora, minute=minuto, second=0, microsecond=0)
    if agora < corte:
        corte -= timedelta(days=1)
    return corte.isoformat()


def _ler_csv() -> pd.DataFrame:
    kwargs = dict(
        sep=config("CLIENTES_CSV_SEP", ","),
        encoding=config("CLIENTES_CSV_ENCODING", "utf-8-sig"),
    )
    local = config("CLIENTES_CSV_LOCAL")
    if local:
        return pd.read_csv(local, **kwargs)

    workspace = config("CLIENTES_ONELAKE_WORKSPACE", "FB_Financeiro")
    caminho = config("CLIENTES_ONELAKE_CAMINHO", "fluxo_excel.Lakehouse/Files/Demografico.csv")
    partes = [pd.read_csv(io.BytesIO(b), **kwargs) for b in baixar_csvs(workspace, caminho)]
    return pd.concat(partes, ignore_index=True)


# max_entries=1: só a janela vigente fica em memória.
@st.cache_data(ttl=26 * 3600, max_entries=1, show_spinner=False)
def _carregar(janela: str) -> pd.DataFrame:
    # `janela` existe só p/ keyar o cache: muda 1x por dia, após o Dataflow
    # gravar o CSV novo.
    df = _ler_csv()
    if df.empty:
        return df

    for col in _NUMERICAS:
        if col in df.columns:
            df[col] = pd.to_numeric(df[col], errors='coerce').astype('Int64')

    # Standardize string values
    string_cols = ['sexo', 'faixa_etaria', 'estado_civil', 'grau_instrucao', 'divulgacao', 'finalidade', 'cidade_cli', 'cidade_obra', 'bairro_cli', 'profissao_cliente']
    for col in string_cols:
        if col in df.columns:
            df[col] = df[col].fillna('Não Informado').astype(str).str.strip().apply(fix_text_values)

    # Normalize gender
    if 'sexo' in df.columns:
        df['sexo'] = df['sexo'].str.replace('Sexo Masculino', 'Masculino', regex=False)
        df['sexo'] = df['sexo'].str.replace('Sexo Feminino', 'Feminino', regex=False)
        # Filter to individual clients (Pessoa Física) as per the original dashboard
        df = df[df['sexo'].isin(['Masculino', 'Feminino'])]

    # Empreendimento (produto): mantém CAPS originais (títulos têm romanos I/II/III
    # e abreviações)
    if 'descr_obra' in df.columns:
        df['descr_obra'] = df['descr_obra'].fillna('Não Informado').astype(str).str.strip()

    # Standardize casing
    if 'cidade_cli' in df.columns:
        df['cidade_cli'] = df['cidade_cli'].str.title().str.strip()
    if 'cidade_obra' in df.columns:
        df['cidade_obra'] = df['cidade_obra'].str.title().str.strip()
    if 'nome_ven' in df.columns:
        df['nome_ven'] = df['nome_ven'].fillna('Não Informado').astype(str).str.title().str.strip()

    # Clean age (filter realistic human range 18-100)
    if 'idade' in df.columns:
        df['idade_limpa'] = pd.to_numeric(df['idade'], errors='coerce')
        # Filter ages: set out-of-range or PJ to NaN
        df.loc[(df['sexo'] == 'Pessoa Jurídica') | (df['idade_limpa'] < 18) | (df['idade_limpa'] > 100), 'idade_limpa'] = pd.NA

    # Month translation mapping
    month_translation = {
        1: "Janeiro", 2: "Fevereiro", 3: "Março", 4: "Abril", 5: "Maio", 6: "Junho",
        7: "Julho", 8: "Agosto", 9: "Setembro", 10: "Outubro", 11: "Novembro", 12: "Dezembro"
    }
    if 'mes_venda' in df.columns:
        df['nome_mes_venda'] = df['mes_venda'].map(month_translation)

    return df


def carregar_clientes() -> pd.DataFrame:
    """Carrega e limpa os dados demográficos de clientes (CSV diário do UAU no OneLake)."""
    try:
        return _carregar(_janela_atual())
    except Exception as e:
        st.warning(f"Erro ao carregar dados de clientes do OneLake: {e}")
        return pd.DataFrame()
