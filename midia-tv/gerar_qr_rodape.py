"""Gera o QR code do rodapé do app da TV (2.14): leva para a página do Mídia Indoor, com a origem ?o=tv
(contada em Administração → Acessos do site). Uso: python3 gerar_qr_rodape.py (precisa de: pip install qrcode pillow)."""
import qrcode
from pathlib import Path
URL = "https://nervia.com.br/midia/?o=tv"
# correção L e borda de 2 módulos: o QR fica pequeno no rodapé, então módulos maiores leem melhor de longe
qr = qrcode.QRCode(error_correction=qrcode.constants.ERROR_CORRECT_L, box_size=10, border=2)
qr.add_data(URL); qr.make(fit=True)
img = qr.make_image(fill_color="#0c1113", back_color="white")
destino = Path(__file__).parent / "app/src/main/res/drawable-nodpi/rodape_qr.png"
img.save(destino); print(destino, img.size, URL, "versão", qr.version)
