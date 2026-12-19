#!/usr/bin/env python3
"""Package pinned MiniWoB++ environments inline for an offline WKWebView."""
from base64 import b64encode
from hashlib import sha256
from pathlib import Path
import re
import sys
from urllib.request import urlopen

REVISION = "63ef788082fc5f51bd8f134ff8135831f6621457"
ROOT = Path(__file__).resolve().parents[1] / ".build/wob"
SOURCE = f"https://raw.githubusercontent.com/Farama-Foundation/MiniWoB-plusplus/{REVISION}/miniwob/html/"
FILES = {
    "miniwob/buy-ticket.html": "fbb1bfcc569c6b9c1ce7b2fdbf46f7e4a3abddbc14b7cee1134cf6cfd6601bf3",
    "miniwob/generate-number.html": "9e911715129bdfbc579bd20e4938d80667de8fc1a76d04181a85f032dcb7551f",
    "miniwob/count-sides.html": "507646195382fb14bbdc7c18137bc6d16af4b58ee479cbdb5c0aaf371015503e",
    "miniwob/form-sequence.html": "27b9ae3726812211a0c55a8f26ebc5599d05d654df91fdebcde41b8143cfb585",
    "miniwob/email-inbox-delete.html": "1b025017f9660b370534487e0284d5eb3646a0c0a28b242c7a1b53bc7b468ee4",
    "miniwob/click-tab-2-medium.html": "da48717ecd9ba9bb89973378169625381df3a6eaaa0661300a88d8fcc396572a",
    "common/special/tic-tac-toe/x.png": "379da923f1a933c5b9b7766791f5a30151c978afdffb59670ef5fbc5944195e8",
    "common/special/tic-tac-toe/o.png": "69cf28b082bcf4eeff65f9ceb4bc8600b6e2a7c6f8acdaceb30435b98137ec87",
    "common/special/social-media/more.png": "042ccf7b9d9fd3ee4947dd8b5b00016b21e331df78292680c57af2893ffe8c04",
    "common/special/social-media/more-hover.png": "de705992298ad7e37f23da48e6f54f199f4c96222d88fab7afbf696cc81504ff",
    "miniwob/click-checkboxes-large.html": "f7a500a6466bfe8650f8090187c9f798857fc9d61cbd3be08c52931cfe756cba",
    "miniwob/scroll-text-2.html": "d33eb413e9c9070ea84bd4ae1206dd2a13fedccdc4ee188c2f1d1e752ba55515",
    "miniwob/identify-shape.html": "70f38bf958a0c5a8628212d3c4d8ad0dedc29b94be0fb694e213e2fcaa47862f",
    "miniwob/tic-tac-toe.html": "7937e190ba7d827f906075417c1d8560d45135075d3666ecc5a40d49232af923",
    "miniwob/social-media.html": "b954f8e8fd1db62a404feb80e29808e1a6bcd55192ae652c2f520e4ec6705647",
    "miniwob/click-collapsible-2-nodelay.html": "ca2bc054b140e3570f88d74d0e212cd7bb7543d59727011566f03b1829a937ad",
    "miniwob/odd-or-even.html": "5a7c911fd323e6c890077df7652963fedce008e95fa08c4e62b4987da18dcbd4",
    "miniwob/click-checkboxes-transfer.html": "1cd4ca8fc36f8080176c183f2a10910034708fcc9d7a56ce88615eaefb0db753",
    "miniwob/click-tab-2.html": "ef8e2e6c354889fb5269f4d25517331c696b15bc798a42d11f7678301d4f4399",
    "miniwob/click-color.html": "1a272583b674874291320183f9a62137d26caae489cfcb88edd9d7286ab0f066",
    "miniwob/social-media-all.html": "5ba403cf66abd1a1d78122d134de9ce22b4d9ed22d071699291bf1f3195126fc",
    "miniwob/choose-date-medium.html": "3fff3638d39d0daa0597a0fb5fa6b26fa95aaad32c93083964e35a8a2dd29fbc",
    "miniwob/read-table.html": "f6367d296342c7302f2fe303f0111b1b10104cea6a201f2fe545462f2ee4dd84",
    "miniwob/read-table-2.html": "a0fdd070c5fda16e644b7962d5c3fe9553bd6ac1421edc8fd9e2b74f237430f3",
    "miniwob/find-word.html": "1e8b18d2efec5dc71f3da9e46f73bea83000f85664e818f707d562d8defccad7",
    "miniwob/simple-arithmetic.html": "aaec2577df9838ea8301820dfbecf257e87f7a9cdf88cfc9e5787200d8294561",
    "miniwob/simple-algebra.html": "5d0f0ab01c7a187da03531f54908d5ed5e51dedaf95fcd88ea37efab9878ee1b",
    "miniwob/enter-text-2.html": "eb1ba64e22267689c82f10561e4a8e839c0ad134266f2f95efcc939f4e01e4fc",
    "miniwob/multi-layouts.html": "e3037895be59fc09cc9b24d9db59150e2f555911176a1ea588b645da5c612f67",
    "miniwob/click-checkboxes.html": "b799bd1749dd603029e7479c56efceb38a425af47c04267fe46f6d7a64ac1895",
    "miniwob/click-checkboxes-soft.html": "2cf9530da48c9f87dd84318db17a1a617856e20312237f4964d78eef37a81b60",
    "core/core.css": "795f8e686125b71e89a21ffe9e03406c6498f1e135175ba63321f3051a720042",
    "core/core.js": "db8f489ab947a3194b99e718bce5e59ea9aaf0a3c35410d8c9c79e56e6123d14",
    "core/d3.v3.min.js": "8ca4da6691fb142cd76283014e887e7c3e61e3b63eff9ebb08eeb5c51d56aafb",
    "common/ui_utils.js": "65301ee11f483df7e9114f3fac2e2938e8b56933fecbed36bce310e2d8d90368",
    "core/jquery-ui/external/jquery/jquery.js": "430f36f9b5f21aae8cc9dca6a81c4d3d84da5175eaedcf2fdc2c226302cb3575",
    "core/jquery-ui/jquery-ui.min.css": "ac1c8f94750b39b12327a5d0c56fdf946dabfb6d91e5d2a202879ff9a5d67e29",
    "core/jquery-ui/jquery-ui.min.js": "28ce75d953678c4942df47a11707a15e3c756021cf89090e3e6aa7ad6b6971c3",
    "core/jquery-ui-hacks.js": "42ad1a94c796b11cf1556ae57a9cf705b74135bdc50807908da6ba0aa8e03610",
    "common/special/search-engine/jquery.twbsPagination.min.js": "201107d483fcdcfc15729d89ad2a79396b0bc3f8839a6b3b2e95e7af3f6db0fb",
    "common/special/navigate-tree/jquery.treeview.css": "28dd4703ae60962dd3480e7a37a9ca4b432b33baa14dbfc3b202accc04942cec",
    "common/special/navigate-tree/jquery.treeview.min.js": "b2254d2d32275f5993020eccbf8c4a216446af5cbc4249f104c0cdb2ae4a9cb3",
    "common/shapes.js": "0160839b9695cef26de53625170a3f4a01dbb6a474ec8fb81a4d6b058dc0d7c0",
    "common/special/book-flight/domestic.js": "493982bee63ce225d2f380f6ced3d38e16abe65d0ac261b4c2286042f79c583f",
    "miniwob/click-tab-2-hard.html": "d24fccfc4f856b9cc57d1ae216645d70f0df0bb18d2f4495cbc85d33e40766ba",
    "miniwob/click-collapsible-2.html": "b3a82fda117ad8f72e534206bb4d87a9df8520e264de6ebb9e557b2aa64fcec7",
    "miniwob/search-engine.html": "6bc2c629001797b047d540ceac33d967445830cc2e0c4426c40364c726350020",
    "miniwob/navigate-tree.html": "80a9d4869a08981396fd6f8cde7d313df86e4f29d206b606e0dd6e910a95ce0f",
    "miniwob/count-shape.html": "49781534a3f1cdb34090c607987add8053f556934362cd3855da37cc8c3f0bf2",
    "miniwob/multi-orderings.html": "f139ef6ad9c53d1448a4e90d9b30f896a0864d4659512728048426688e19cf42",
    "miniwob/click-button-sequence.html": "6e47da84af1abd96b52866b3547725f9256d89ae5a349230858a59fb70cb2d06",
    "miniwob/use-spinner.html": "7a8f15f34c67d13b108050985af04be16ffb09755736c15a4571564432c1f485",
    "miniwob/book-flight.html": "4f1111aa722cb39e064d4628efde66bda872cf0aace1dd7156f0622de3e1a5d6",
    "miniwob/choose-date.html": "06688c63a7ee3c1308ffd5f8382614ac42c85b2e31c012ec167b2b089ebf028e",
    "miniwob/daily-calendar.html": "312a0f44ede576652c9db6e6e7d9b4f4d1d836a429faaf963abf6ac35cc865cb",
    "miniwob/order-food.html": "7bb53c663b13fad34c154d31032baba300bd2d51337e77f2936ee9c845aa6703",
    "miniwob/phone-book.html": "2b77ae66bba7f0db4b69f6c668a752f42ef45b166e18ab6f2c149476535c5974",
    "miniwob/form-sequence-2.html": "b2b062935c33930fc702eb7500c8f41eceb8e4d1fcdca7aefb9ad4a70c9d68ea",
    "miniwob/text-transform.html": "1f13ffbf1aebdce6e99bee1e06e368c4c7382b712fe47ce8ab80febc7562f44f",
    "miniwob/use-autocomplete.html": "adae9f156209bde36c9ab134d7c06efecb2567921ce4d3a7cb6d203d11b6195f",
    "miniwob/click-menu-2.html": "c6002c55f68d649395e05a94187de23d73ec62eeec981cc3a1b6cf851735f845",
    "miniwob/guess-number.html": "feb3c36729b8971af52a2bb541521951b62f91cf67c326ac58131d13ab4b6f25",
    "miniwob/ascending-numbers.html": "685383d765b820c59c3b92c4b195d97e3822ea5f5a8219dc1ceb1c2dc6e0443f",
    "miniwob/find-greatest.html": "087142af9245e4f9e641351e24da2e8e42ff7791a151354a434a9b573fc17686",
    "miniwob/visual-addition.html": "42fa2a627721582d2dae15716e59691ac1e87ade875dc2be21db167ccd935b4d",
    "miniwob/grid-coordinate.html": "a2233d74dbefa8667256989c8344b82cb4fc971baf1e7d965e0259f9d2e35020",
    "miniwob/email-inbox-important.html": "a83cfb9dd26d2e050f4ebae79c1f74dbd9221bf6f17fb15c735b1bb3a336beff",
    "miniwob/click-dialog-2.html": "dc469c5e7085af357f3ebea68b9b5338556c9bd98890bff43ce9086484c176c1",
    "miniwob/number-checkboxes.html": "141c283ffd63514deba3cd1bd288931c8afdd301af0e3699942ede82a978fc88",
    "miniwob/click-shades.html": "3ac288fafe383ac0bd418ba5dc41fb0c20885c6dd62246a9b3017941212657bf",
    "miniwob/social-media-some.html": "da734f669863dc2684ca6cabe049a8ebb673d68970ac19cf7acc7769b9890234",
    "miniwob/text-editor.html": "d376e4a8e0eafae58937222fd97e1c608d5abacb9f8fe19ab5408dec26e85811",
    "miniwob/choose-list.html": "ecf216009d4a0dda4d8beab574d03c2919ee6d44f7b9c6e850e26f3d8abe9586",
    "miniwob/click-shape.html": "4ccabc5803e4d06600e9d24a32027d18785c5c81881b47af9b8981e7cdf4f058",
    "miniwob/click-scroll-list.html": "f935c0aff5bd95887a690510eadeea18cf8857d8708475bfbf17f57d8bec9baf",
    "miniwob/enter-time.html": "4d4b7eb8fdd1f928d744015daaaf77fec2893225e1bfcb568c16e86e446f611b",
    "miniwob/click-option.html": "b918237b51a1b364d990714deffbec9942dc8c1fac0920dce06adb2c07c5da6e",
    "miniwob/click-pie.html": "4bed38697d9256da42cf166e3d584083a3f1d206d0504e6f62ea03ce3bbd0fcf",
    "common/special/email-inbox/search.png": "4a555920ee4706a0cc8d049af8c89fcb4bf810e20cf592f68adcd8b830e199c8",
    "common/special/email-inbox/left-arrow.png": "38c89acb2dcc7e03c439e024520ca3e6c1a4352b46d82badbfbc22db2a6f248f",
    "common/special/email-inbox/star.png": "bdc602208c586f8ad33206870f47b76675d0b5ce7ff01abeb324e795ed865fb8",
    "common/special/email-inbox/star-clicked.png": "923d28e1b4dcbe0bbcb14185ce1638ae81993beea1ba731936ea593727d76241",
    "common/special/email-inbox/delete.png": "8ad69e8d19c866e6dd5a6dfc33d7ffc2001dc2440b1168a69512cdbe89d62945",
    "common/special/email-inbox/left-arrow-white.png": "c02c687b2aabe57ab3c1359d5b96cd72bbb9905dc17a71bec6e7fb67b61428e3",
    "common/special/email-inbox/reply.png": "e16ebf20e8cd8869c9ed6ac62049c6a4463950f2f3dfd8cc34a4f2ab01e25441",
    "common/special/email-inbox/forward.png": "d617e91fd8b0bfb5540aaec5d62f3040bc13198cfd5cc30d041430e296d91985",
    "common/special/email-inbox/send.png": "93b59a3c739f01b53a24ccedcc121c2d2cfac355b91b254a126ec35771c1075f",
    "common/special/social-media/reply.png": "638475aea2f7892e2f17268c9f0d5d726f8f447d616cbd3722945b80e528a276",
    "common/special/social-media/reply-hover.png": "306dd3f637969aa1484ee54cac8d25f4c1a3077a22981d085d3a3722a6680817",
    "common/special/social-media/retweet.png": "221131c2bf5f301b4050e403573504e7c8b484cf5a14f9e81ff7d52c4b80df1d",
    "common/special/social-media/retweet-hover.png": "680e7260366605c4c1a5c40ee974d6d7eda0a1f9a003a5755265ac085757d8db",
    "common/special/social-media/like.png": "081ca9be70ab63ed5dab9d85ba237618347ec14862de1263dd5bda4e405be6e1",
    "common/special/social-media/like-hover.png": "9004c4a73690125bef7bf5e776f7b83fe1ea0483e84a3e7d3ea420f48d81a8c8",
    "common/special/social-media/share.png": "596fcc3e8289818de8c67643e55d6cdcee41cd6c6054c526d1b4140fe0b1839c",
    "common/special/social-media/share-hover.png": "8520b8ff076a130679f5cd2d57c2d76d3af83fc45e49118d7fcb5714ae7867f3",
    "common/special/checkbox-numbers/ch_0.png": "232c7f3106837500910564d35155f1a06a2d95f8939f87c9b5d0801dc48c55fe",
    "common/special/checkbox-numbers/ch_1.png": "69a408b3f1859c4e3ef5973a5362322f2df740dccb59c4448dba5b430cc89c05",
    "common/special/checkbox-numbers/ch_2.png": "5fa4fae7ee713a9d75fddb5064236ac2e1645217e2379f9732b83731b618a5ec",
    "common/special/checkbox-numbers/ch_3.png": "112e0b4e5e1cad652821a3c0431b7a9c0afb9985c00afaf9451791933c15b2d7",
    "common/special/checkbox-numbers/ch_4.png": "90e297031a9fecd6016d4227d068a49c31b26cc212648a024eeff9e182fc05a0",
    "common/special/checkbox-numbers/ch_5.png": "872e25c4eba83f49a3806406fd0722c401343fabffebd6987729f8aeaafba7f9",
    "common/special/checkbox-numbers/ch_6.png": "300589af6b4fcb48f6ffa730b278d44c4794e14dba37ea9a2f8f4af49e3a99d3",
    "common/special/checkbox-numbers/ch_7.png": "a33bdeb6f61c84f278527b64992ba7b109f85c34611667c6063f28bee19b63cd",
    "common/special/checkbox-numbers/ch_8.png": "cbc46ab5434b5c409587896318e7ba054c74cad1087616a4d88db1b9e9d2323b",
    "common/special/checkbox-numbers/ch_9.png": "27e96b8b591249ec37ac703941c4500df289fd00bea9bc1f7e40dfca496e72ea",
    "common/special/text-editor/quill.snow.css": "f30ae6c12c7dbf1bbcad25904abfef7dc56340f482ed4ba71cd5d05bffefcbbb",
    "common/special/text-editor/quill.min.js": "86c95c548361e9963f42564fb712f5d76d562b2cca1299e22f885b937da9d90d",
    "common/special/click-pie/raphael.min.js": "0a02d6021c8cf2597497dfad2df84ef4f952dc049e7dff68fbd010f953fb46a6",
    "common/special/click-pie/raphael.icons.min.js": "51777d20fdcc55bc673839642611f675c61ab0e20ed7e256092edb3fc36146b2",
    "common/special/click-pie/wheelnav.min.js": "0d1ce8836d0e136fb064113ee7f71c0c6183a0c3cb61731532b8db964dd14912",
}
CSP = """<meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data:; form-action 'none'; base-uri 'none'">"""


def verified(path):
    if path not in FILES:
        raise ValueError("unexpected dependency")
    target = ROOT / path
    if target.is_symlink():
        raise ValueError("unexpected symlink")
    if target.exists():
        raw = target.read_bytes()
    else:
        with urlopen(SOURCE + path, timeout=20) as response:
            raw = response.read(400_000)
    if sha256(raw).hexdigest() != FILES[path]:
        raise ValueError("unexpected source revision for " + path)
    if not target.exists():
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(raw)
    return raw


def read(path):
    return verified(path).decode("utf-8")


def icon(match):
    raw = verified(match[1])
    if not raw.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError("invalid PNG")
    return "data:image/png;base64," + b64encode(raw).decode("ascii")


def package(path):
    page = read(path).replace("<head>", "<head>" + CSP, 1)
    page = re.sub(r'<link [^>]*href="\.\./([^"]+)"[^>]*>', lambda m: "<style>" + read(m[1]) + "</style>", page)
    page = re.sub(r'<script src="\.\./([^"]+)"></script>', lambda m: "<script>" + read(m[1]).replace("</script>", r"<\/script>") + "</script>", page)
    # Use pinned icons in place. A missing icon changes the exercise,
    # and the offline web view must never fetch an external resource.
    page = re.sub(r"\.\./(common/special/[A-Za-z0-9_/.-]+\.png)", icon, page)
    if CSP not in page or re.search(r'<(?:script|link)\b[^>]+(?:src|href)="(?!data:)',page):
        raise ValueError("incomplete inline package " + path)
    result = ROOT / Path(path).name
    if result.is_symlink():
        raise ValueError("unexpected symlink")
    result.write_bytes(page.encode())
    return sha256(result.read_bytes()).hexdigest()


if __name__ == "__main__":
    for src in FILES:
        if src.endswith(".html"):
            digest = package(src)
            print(Path(src).stem, digest)
