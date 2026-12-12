"""Gera o QR code do rodapé do app da TV (2.14). Endereço curto em maiúsculas (modo alfanumérico) = QR versão 1, 21×21:
o menor possível, para ler mesmo com a faixa fina numa TV 1280×720. /M leva a /midia/?o=tv (site/_redirects).
Um pixel por módulo: o app amplia sem suavizar (filterBitmap = false), então os quadrados ficam nítidos.
Uso: python3 gerar_qr_rodape.py (precisa de: pip install qrcode pillow)."""
import qrcode
from pathlib import Path
URL = "HTTPS://NERVIA.COM.BR/M"
qr = qrcode.QRCode(error_correction=qrcode.constants.ERROR_CORRECT_L, box_size=1, border=1)
qr.add_data(URL); qr.make(fit=True)
img = qr.make_image(fill_color="#0c1113", back_color="white")
destino = Path(__file__).parent / "app/src/main/res/drawable-nodpi/rodape_qr.png"
img.save(destino); print(destino, img.size, URL, "versão", qr.version)
