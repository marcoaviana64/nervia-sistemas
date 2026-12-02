"""Confere, de forma independente, a assinatura da NFC-e (infNFe) e do evento de cancelamento gerados por nfce.ts.

Usa o C14N da biblioteca padrão do Python (não o lxml: ver testes/conferir_assinatura.py).
Uso: python3 -I conferir_nfce.py arquivo.xml cert.pem   (arquivo com um <NFe> ou um <envEvento>)
"""
import base64, hashlib, re, sys
import xml.etree.ElementTree as ET
from cryptography import x509
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import padding

NFE, DS = "http://www.portalfiscal.inf.br/nfe", "http://www.w3.org/2000/09/xmldsig#"
texto = open(sys.argv[1], encoding="utf-8").read()
cert_ref = x509.load_pem_x509_certificate(open(sys.argv[2], "rb").read())
canon = ET.canonicalize(texto)
tag = "infNFe" if "<infNFe" in canon else ("infInut" if "<infInut" in canon else "infEvento")
inf = re.search(rf"<{tag} (Id=\"[^\"]+\".*?</{tag}>)", canon, re.S).group(1)
si = re.search(r"<SignedInfo>(.*?)</SignedInfo>", canon, re.S).group(1)
dig = re.search(r"<DigestValue>([^<]+)</DigestValue>", canon).group(1)
sig = re.search(r"<SignatureValue>([^<]+)</SignatureValue>", canon).group(1)
c = re.search(r"<X509Certificate>([^<]+)</X509Certificate>", canon).group(1)
c14n_inf = f'<{tag} xmlns="{NFE}" {inf}'.encode()
assert base64.b64encode(hashlib.sha1(c14n_inf).digest()).decode() == dig, "digest diverge"
cert = x509.load_der_x509_certificate(base64.b64decode(c))
assert cert == cert_ref, "certificado embutido diferente"
cert.public_key().verify(base64.b64decode(sig), f'<SignedInfo xmlns="{DS}">{si}</SignedInfo>'.encode(), padding.PKCS1v15(), hashes.SHA1())
idv = re.match(r'Id="([^"]+)"', inf).group(1)
assert f'URI="#{idv}"' in si, "Reference não aponta para o Id"
print(f"Assinatura OK ({tag} {idv})")
