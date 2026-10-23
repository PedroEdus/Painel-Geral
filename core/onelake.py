"""Leitura de arquivos do OneLake (Microsoft Fabric) via service principal.

Mesmo padrão do Painel do Milhão (data/onelake.py): autentica com o service
principal do Azure AD, lista a pasta e baixa os arquivos. O nome do arquivo
gravado pelo Fabric pode mudar a cada execução — nunca assumir nome fixo.
"""
import os

import streamlit as st
from dotenv import load_dotenv

load_dotenv()

ACCOUNT_URL = "https://onelake.dfs.fabric.microsoft.com"


def config(chave: str, padrao: str | None = None) -> str | None:
    """Lê configuração: st.secrets (Streamlit Cloud) → .env/ambiente → padrão."""
    try:
        if chave in st.secrets:
            return str(st.secrets[chave])
    except Exception:
        pass  # sem secrets.toml (desenvolvimento local)
    return os.getenv(chave) or padrao


def _file_system(workspace: str):
    from azure.identity import ClientSecretCredential
    from azure.storage.filedatalake import DataLakeServiceClient

    chaves = ("AZURE_TENANT_ID", "AZURE_CLIENT_ID", "AZURE_CLIENT_SECRET")
    faltando = [c for c in chaves if not config(c)]
    if faltando:
        raise RuntimeError(f"Secrets ausentes: {', '.join(faltando)}")

    credential = ClientSecretCredential(
        tenant_id=config("AZURE_TENANT_ID"),
        client_id=config("AZURE_CLIENT_ID"),
        client_secret=config("AZURE_CLIENT_SECRET"),
    )
    service = DataLakeServiceClient(account_url=ACCOUNT_URL, credential=credential)
    return service.get_file_system_client(workspace)


def baixar_csvs(workspace: str, caminho: str) -> list[bytes]:
    """
    Baixa o conteúdo dos .csv de `caminho` no workspace.

    `caminho` pode ser um arquivo .csv ou uma pasta (relativo ao workspace,
    ex.: "lh_x.Lakehouse/Files/clientes"). Numa pasta, lê TODOS os .csv do
    primeiro nível: o Fabric pode particionar a saída em vários part-*.csv.
    """
    fs = _file_system(workspace)

    if caminho.lower().endswith(".csv"):
        arquivos = [caminho]
    else:
        arquivos = sorted(
            p.name for p in fs.get_paths(path=caminho, recursive=False)
            if not p.is_directory and p.name.lower().endswith(".csv")
        )
        if not arquivos:
            raise FileNotFoundError(f"Nenhum .csv encontrado em '{caminho}'")

    return [fs.get_file_client(a).download_file().readall() for a in arquivos]
