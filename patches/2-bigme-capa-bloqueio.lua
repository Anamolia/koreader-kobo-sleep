--[[
KOReader user patch: usa a capa do livro aberto como tela de bloqueio do BigMe B6.

O app de standby da BigMe (com.xrz.standby) exibe /data/xrz/standby.png sempre
que esse arquivo existe. Este patch grava a capa do livro nesse arquivo assim que
o livro termina de abrir, então ao bloquear o aparelho a capa ja esta la.

Com o 2-faixa-descanso-kobo.lua instalado, a faixa "Em repouso" ou os cartões de
progresso do Kobo são desenhados por cima da capa. Como o progresso muda, a imagem é
regravada ATRASO segundos depois da última troca de página.

Instalar em: /sdcard/koreader/patches/2-bigme-capa-bloqueio.lua
]]

-- "fit": capa inteira com margens brancas | "fill": preenche a tela cortando as bordas
local MODO = "fit"
local DESTINO = "/data/xrz/standby.png"
local ATRASO = 15 -- segundos parado na página antes de regravar (só com a sobreposição Kobo)

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local ReaderUI = require("apps/reader/readerui")
local ReaderView = require("apps/reader/modules/readerview")
local RenderImage = require("ui/renderimage")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")
local logger = require("logger")

pcall(ffi.cdef, "int chmod(const char *, unsigned int);")

local function montarImagem(cover, W, H)
    local cw, ch = cover:getWidth(), cover:getHeight()
    local escala
    if MODO == "fill" then
        escala = math.max(W / cw, H / ch)
    else
        escala = math.min(W / cw, H / ch)
    end
    local nw, nh = math.floor(cw * escala + 0.5), math.floor(ch * escala + 0.5)
    local scaled = RenderImage:scaleBlitBuffer(cover, nw, nh)

    local canvas = Blitbuffer.new(W, H, Blitbuffer.TYPE_BBRGB32)
    canvas:fill(Blitbuffer.COLOR_WHITE)
    -- centraliza (no modo "fill" corta o que sobra usando offset na origem)
    local dx, dy = math.floor((W - nw) / 2), math.floor((H - nh) / 2)
    local ox, oy = 0, 0
    if dx < 0 then ox, dx = -dx, 0 end
    if dy < 0 then oy, dy = -dy, 0 end
    canvas:blitFrom(scaled, dx, dy, ox, oy, math.min(nw, W), math.min(nh, H))
    if scaled ~= cover then scaled:free() end
    return canvas
end

local function gravarCapa(ui)
    if not ui or not ui.document or not ui.bookinfo then return end
    local cover = ui.bookinfo:getCoverImage(ui.document)
    if not cover then
        logger.info("bigme-capa: livro sem capa")
        return
    end
    local W, H = Device.screen:getRawSize().w, Device.screen:getRawSize().h
    if W > H then W, H = H, W end -- o standby sempre usa a orientacao retrato
    local canvas = montarImagem(cover, W, H)
    cover:free()

    -- Sobreposição do Kobo (2-faixa-descanso-kobo.lua), se instalada
    local kobo = package.loaded["descanso_kobo"]
    if kobo then
        local ok, widgets = pcall(kobo.sobreposicao, ui, W, H)
        if ok then
            for _, w in ipairs(widgets or {}) do
                local pos = w.overlap_offset or { 0, 0 }
                w:paintTo(canvas, pos[1], pos[2])
                if w.free then w:free() end
            end
        else
            logger.warn("bigme-capa: sobreposicao kobo:", widgets)
        end
    end

    -- grava direto no destino: o SELinux do B6 nao deixa apps renomearem arquivos ali
    local ok, err = pcall(canvas.writePNG, canvas, DESTINO)
    canvas:free()
    if not ok then
        logger.warn("bigme-capa: falha ao gravar", err)
        return
    end
    -- o app de standby roda como outro usuario: precisa poder ler o arquivo
    pcall(function() ffi.C.chmod(DESTINO, 420) end) -- 0644
    logger.info("bigme-capa: capa gravada em", DESTINO)
end

local ui_atual -- livro aberto agora

local function regravar()
    if not (ui_atual and ui_atual.document) then return end
    local ok, err = pcall(gravarCapa, ui_atual)
    if not ok then logger.warn("bigme-capa: erro", err) end
end

-- O menu do Kobo chama isto quando o estilo ou a meta mudam
package.loaded["bigme_capa"] = { regravar = regravar }

-- Progresso mudou: regrava quando o leitor ficar ATRASO segundos na mesma página
local function agendar(view)
    if not package.loaded["descanso_kobo"] or view.ui ~= ui_atual then return end
    UIManager:unschedule(regravar)
    UIManager:scheduleIn(ATRASO, regravar)
end
for _, evento in ipairs{ "onPageUpdate", "onPosUpdate" } do
    local orig = ReaderView[evento]
    ReaderView[evento] = function(self, ...)
        local ret = orig(self, ...)
        pcall(agendar, self)
        return ret
    end
end

local orig_init = ReaderUI.init
ReaderUI.init = function(self, ...)
    local ret = orig_init(self, ...)
    ui_atual = self
    -- roda logo depois da abertura sem atrasar a primeira pagina
    UIManager:nextTick(function()
        local ok, err = pcall(gravarCapa, self)
        if not ok then logger.warn("bigme-capa: erro", err) end
    end)
    return ret
end
