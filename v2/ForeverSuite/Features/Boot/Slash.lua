-- Module: Features/Boot/Slash.lua
-- Responsibility: Registers /fs, /fs2, /way, /way2, /fsdb slash commands (extracted from Bootstrap.lua via Strangler Fig).
-- Layer: Features
local _, ns = ...
ns.Features = ns.Features or {}
ns.Features.Boot = ns.Features.Boot or {}

local tostring = tostring
local string_match = string.match
local string_lower = string.lower

function ns.Features.Boot.RegisterSlashCommands(syncDirectorState)
    if type(_G.SlashCmdList) ~= "table" then
        return false
    end

    local function HandleMainSlash(raw)
        local trimmed = string_match(tostring(raw or ""), "^%s*(.-)%s*$") or ""
        local cmd, rest = string_match(trimmed, "^(%S+)%s*(.*)$")
        cmd = cmd and string_lower(cmd) or ""
        if cmd == "move" then
            local unlocked, reason = ns.UI.HudLayout:ToggleUnlock()
            if reason == "IN_COMBAT" then
                ns.Api.SafeAPI.Print("전투 중에는 HUD 이동 모드를 켤 수 없습니다.")
            else
                if type(syncDirectorState) == "function" then
                    syncDirectorState(nil, true)
                end
                ns.Api.SafeAPI.Print(unlocked and "HUD 이동·크기·숨김 편집 모드 활성화 (/fs move)" or "HUD 위치 잠금")
            end
        elseif cmd == "hud" then
            local hSub, hArg = string_match(rest or "", "^(%S+)%s*(.*)$")
            hSub = hSub and string_lower(hSub) or ""
            if hSub == "on" or hSub == "show" then
                local ok, reason = ns.UI.HudLayout:SetAllHudsEnabled(true)
                if ok then
                    ns.Api.SafeAPI.Print("ForeverSuite 전체 HUD 표시 ON")
                else
                    ns.Api.SafeAPI.Print("HUD 표시 변경 불가 (" .. tostring(reason) .. ")")
                end
            elseif hSub == "off" or hSub == "hide" then
                local ok, reason = ns.UI.HudLayout:SetAllHudsEnabled(false)
                if ok then
                    ns.Api.SafeAPI.Print("ForeverSuite 전체 HUD 숨김 OFF (/fs hud on 으로 복구)")
                else
                    ns.Api.SafeAPI.Print("HUD 숨김 변경 불가 (" .. tostring(reason) .. ")")
                end
            elseif hSub == "scale" then
                local sc = tonumber(hArg)
                if sc and sc >= 0.60 and sc <= 1.50 then
                    local ok, reason = ns.Api.ProfileStore:Set("ui", "hudScale", math.floor(sc * 100 + 0.5) / 100)
                    if ok then
                        ns.Api.SafeAPI.Print("전체 HUD 크기 배율 적용: " .. tostring(math.floor(sc * 100 + 0.5)) .. "%")
                    else
                        ns.Api.SafeAPI.Print("HUD 크기 변경 불가 (" .. tostring(reason) .. ") - 비전투 상태에서 시도하세요.")
                    end
                else
                    ns.Api.SafeAPI.Print("사용법: /fs hud scale <0.60~1.50> (예: /fs hud scale 0.85)")
                end
            else
                local nextOn = not ns.UI.HudLayout:IsAllHudsEnabled()
                local ok, reason = ns.UI.HudLayout:SetAllHudsEnabled(nextOn)
                if ok then
                    ns.Api.SafeAPI.Print(nextOn and "ForeverSuite 전체 HUD 표시 ON" or "ForeverSuite 전체 HUD 숨김 OFF (/fs hud 로 다시 켜기)")
                else
                    ns.Api.SafeAPI.Print("HUD 상태 변경 불가 (" .. tostring(reason) .. ")")
                end
            end
        elseif cmd == "home" or cmd == "codex" or cmd == "ledger" or cmd == "settings" or cmd == "utilities" or cmd == "fonts"
            or cmd == "dungeons" or cmd == "bis" or cmd == "professions" or cmd == "goldguide" or cmd == "questguide" or cmd == "partyfinder"
            or cmd == "diagnostics"
        then
            local win = ns.UI.CommandHub:EnsureWindow()
            win:Show()
            ns.UI.CommandHub:SelectPage(cmd)
        elseif cmd == "train" then
            ns.Features.CharacterAssistModule:PrintTrainableSummary()
        elseif cmd == "gdkp" then
            ns.Features.UtilitiesPage:HandleGdkpCommand(rest)
        elseif cmd == "farm" then
            ns.Features.TradeLogModule:HandleFarmCommand(rest)
        elseif cmd == "fav" then
            ns.Features.UtilitiesPage:HandleFavCommand(rest)
        elseif cmd == "profile" then
            ns.Features.UtilitiesPage:HandleProfileCommand(rest)
        elseif cmd == "kw" then
            ns.Features.ChatToolsModule:SetKeywords(rest)
        elseif cmd == "spam" then
            ns.Features.ChatToolsModule:SetSpamKeywords(rest)
        elseif cmd == "chat" then
            ns.Features.ChatToolsModule:HandleChatCommand(string_lower(rest or ""))
        elseif cmd == "raid" then
            if ns.Features.RaidFrameSuite then
                local rSub = string_lower(string_match(rest or "", "^(%S+)") or "")
                if rSub == "preset" or rSub == "cell" then
                    ns.Features.RaidFrameSuite:ApplyCellGridPreset()
                else
                    local r = ns.Features.RaidFrameSuite:GetReadinessSummary()
                    local tracked = ns.Features.RaidFrameSuite:GetTrackedFrameCount()
                    ns.Api.SafeAPI.Print("공대·파티 프레임: " .. r.frameSummary .. " (추적 " .. tostring(tracked) .. "개) | 보스모드: " .. r.bossSummary .. " · /fs raid preset 으로 Cell 스타일 적용")
                end
            end
        elseif cmd == "clickcast" then
            if ns.Features.RaidFrameSuite then
                local ok, st = ns.Features.RaidFrameSuite:OpenClickCastSettings()
                if not ok then
                    ns.Api.SafeAPI.Print("클릭 시전 설정을 열 수 없습니다: " .. tostring(st) .. " (비전투 시 설정 > 단축키 > 클릭 시전)")
                end
            end
        elseif cmd == "rsroute" then
            if ns.Bridges and ns.Bridges.RareScanner and type(ns.Bridges.RareScanner.TriggerRoute) == "function" then
                local ok, st = ns.Bridges.RareScanner:TriggerRoute()
                if not ok then
                    ns.Api.SafeAPI.Print("RareScanner 경로 연동 불가: " .. tostring(st) .. " (RareScanner 설치 및 비전투 시 /rs route 사용)")
                end
            end
        elseif cmd == "diag121" then
            if ns.Api and ns.Api.Compat121 and type(ns.Api.Compat121.FormatDiagnosticSummary) == "function" then
                ns.Api.SafeAPI.Print(ns.Api.Compat121:FormatDiagnosticSummary(true))
            end
        elseif cmd == "proc" then
            local pSub, pArg = string_match(rest or "", "^(%S+)%s*(.*)$")
            pSub = pSub and string_lower(pSub) or ""
            if pSub == "add" and pArg ~= "" and ns.Features.ProcCooldownHud then
                local sid = tonumber(pArg)
                local rule = sid and { kind = "spell_proc", spellId = sid } or { kind = "aura", auraName = pArg }
                local ok, norm = ns.Features.ProcCooldownHud:AddFixedProcRule(rule)
                if ok then
                    ns.Api.SafeAPI.Print("고정 스키마 발동(Proc) 규칙 추가: " .. tostring(norm.label or pArg))
                else
                    ns.Api.SafeAPI.Print("발동(Proc) 규칙 추가 실패: " .. tostring(norm))
                end
            elseif pSub == "list" and ns.Features.ProcCooldownHud then
                local list = ns.Features.ProcCooldownHud:ListFixedProcRules()
                if #list == 0 then
                    ns.Api.SafeAPI.Print("등록된 사용자 발동(Proc) 규칙이 없습니다. (기본 내장 규칙은 자동 활성)")
                else
                    local parts = {}
                    for i = 1, #list do
                        parts[#parts + 1] = tostring(i) .. ") " .. tostring(list[i].label or list[i].auraName or list[i].id)
                    end
                    ns.Api.SafeAPI.Print("발동(Proc) 규칙 (" .. tostring(#list) .. "개): " .. table.concat(parts, " | "))
                end
            elseif (pSub == "remove" or pSub == "del") and pArg ~= "" and ns.Features.ProcCooldownHud then
                local ok, res = ns.Features.ProcCooldownHud:RemoveFixedProcRule(pArg)
                if ok then
                    ns.Api.SafeAPI.Print("발동(Proc) 규칙 삭제 완료 (" .. tostring(res) .. "건): " .. tostring(pArg))
                else
                    ns.Api.SafeAPI.Print("발동(Proc) 규칙을 찾지 못했습니다: " .. tostring(pArg))
                end
            elseif pSub == "clear" and ns.Features.ProcCooldownHud then
                ns.Features.ProcCooldownHud:ClearFixedProcRules()
                ns.Api.SafeAPI.Print("사용자 발동(Proc) 규칙을 모두 초기화했습니다.")
            else
                ns.Api.SafeAPI.Print("사용법: /fs proc add <오라명|주문ID> | list | remove <키> | clear")
            end
        elseif cmd == "gph" then
            if ns.Features.LedgerPage then
                local gSub = string_lower(string_match(rest or "", "^(%S+)") or "")
                if gSub == "reset" then
                    ns.Features.LedgerPage:ResetGphSession()
                    ns.Api.SafeAPI.Print("실시간 GPH 세션을 저장 후 초기화했습니다.")
                else
                    local gph = ns.Features.LedgerPage:GetLiveGphBreakdown()
                    if gph then
                        ns.Api.SafeAPI.Print("시간당 수익(GPH): " .. ns.Domain.LedgerModel.FormatCopper(gph.totalGph) .. "/h [현금 "
                            .. ns.Domain.LedgerModel.FormatCopper(gph.rawCoinGph) .. " · 루팅 "
                            .. ns.Domain.LedgerModel.FormatCopper(gph.lootMarketGph) .. " · 채집 "
                            .. ns.Domain.LedgerModel.FormatCopper(gph.gatherMarketGph) .. " | " .. tostring(gph.priceTag) .. "]")
                    else
                        ns.Api.SafeAPI.Print("시간당 수익(GPH): 10초 이상 플레이 후 자동 집계됩니다. (/fs gph reset 으로 초기화)")
                    end
                end
            end
        elseif cmd == "watch" then
            ns.Features.PartyFinderPage:SetWatchKeywords(rest)
        elseif cmd == "quickloot" or cmd == "boss" then
            local sub = string_lower(string_match(rest or "", "^(%S+)") or "")
            if sub == "undo" then
                ns.Features.DungeonBrowserPage:UndoLastReset()
            elseif sub == "reset" then
                ns.Features.DungeonBrowserPage:ResetActiveRunChecklist()
            else
                ns.Features.DungeonBrowserPage:ToggleQuickLootPopup()
            end
        elseif cmd == "channel" then
            ns.Features.ChatToolsModule:JoinChannel(rest ~= "" and rest or "파티찾기")
        elseif cmd == "greet" then
            local gKind, gText = string_match(rest or "", "^(%S+)%s+(.+)$")
            if gKind == "join" or gKind == "welcome" then
                ns.Features.AutoGreetingModule:SetCustomMessage(gKind, gText)
                ns.Api.SafeAPI.Print("자동 인사(" .. gKind .. ") 문구 저장됨: " .. gText)
            elseif gKind == "filter" then
                ns.Features.AutoGreetingModule:SetExcludedBuffs(gText)
                ns.Api.SafeAPI.Print("버프 감사 제외 목록 저장됨: " .. gText)
            else
                ns.Api.SafeAPI.Print("사용법: /fs greet <join|welcome|filter> <문구>")
            end
        elseif cmd == "preset" then
            local pSub, pArg = string_match(rest or "", "^(%S+)%s*(.*)$")
            pSub = pSub and string_lower(pSub) or ""
            if pSub == "cvar" then
                ns.Features.PresetManagerModule:ApplyRecommendedGameCVars()
            elseif pSub == "barsave" then
                ns.Features.PresetManagerModule:SaveActionBarLoadout(pArg)
            elseif pSub == "barload" then
                ns.Features.PresetManagerModule:RestoreActionBarLoadout(pArg)
            elseif pSub == "import" then
                ns.Features.PresetManagerModule:ImportEditModeLayout(pArg, "ForeverSuite")
            elseif pSub == "sync" then
                ns.Features.PresetManagerModule:SyncSharedSettingsToChar()
                ns.Api.SafeAPI.Print("계정 설정을 캐릭터에 동기화했습니다.")
            elseif pSub == "load" then
                ns.Features.PresetManagerModule:RestoreSharedSettingsFromChar()
            else
                ns.Api.SafeAPI.Print("사용법: /fs preset <cvar|barsave|barload|import|sync|load>")
            end
        elseif cmd == "cd" then
            local cSub, cArg = string_match(rest or "", "^(%S+)%s*(.*)$")
            cSub = cSub and string_lower(cSub) or ""
            if cSub == "add" then
                ns.Features.ProcCooldownHud:AddCustomCooldown(cArg)
            elseif cSub == "clear" then
                ns.Features.ProcCooldownHud:ClearCustomCooldowns()
            else
                ns.Api.SafeAPI.Print("사용법: /fs cd <add <spellID>|clear>")
            end
        elseif cmd == "pg" or cmd == "partygrid" then
            if ns.Features.PartyGridHud then
                ns.Features.PartyGridHud:HandleSlash(rest)
            end
        elseif cmd == "party" then
            ns.Features.ChatToolsModule:PrintPartyClassRoster()
            if ns.Features.PartyStatusHud and ns.Api.GameAdapters.IsInGroupSafe() then
                ns.Features.PartyStatusHud:TogglePanel()
            end
        elseif cmd == "pstatus" or cmd == "partystatus" then
            if ns.Features.PartyStatusHud then
                ns.Features.PartyStatusHud:TogglePanel()
            end
        elseif cmd == "protect" then
            ns.Features.MerchantModule:ToggleProtectItem(rest)
        elseif cmd == "cheap" then
            ns.Features.MerchantModule:PrintCheapestItems()
        elseif cmd == "layer" then
            local layer = ns.Api.GameAdapters.GetZoneLayerID("target")
            ns.Api.SafeAPI.Print(layer and ("현재 대상 위상(ZoneUID): #" .. tostring(layer)) or "대상을 선택하면 위상(ZoneUID)을 확인할 수 있습니다.")
        elseif cmd == "xp" then
            ns.Features.QoLModule:HandleXPCommand(rest)
        elseif cmd == "pull" then
            ns.Features.EncounterTimerHud:HandlePullCommand(rest)
        elseif cmd == "timer" then
            ns.Features.EncounterTimerHud:PrintStatus()
        elseif cmd == "clearway" then
            ns.Features.NavigationHud:Clear()
            ns.Api.SafeAPI.Print("웨이포인트를 해제했습니다.")
        elseif cmd == "bridges" then
            if ns.Bridges and ns.Bridges.BridgeHost then
                local summary = ns.Bridges.BridgeHost:GetSummary()
                local parts = {}
                for i = 1, #summary do
                    local s = summary[i]
                    parts[#parts + 1] = s.target .. "=" .. s.state
                end
                ns.Api.SafeAPI.Print("외부 브리지 공존 상태: " .. table.concat(parts, " | "))
            end
        elseif cmd == "reset" then
            if ns.Bridges and ns.Bridges.BridgeHost then
                ns.Bridges.BridgeHost:Reset(rest ~= "" and rest or nil)
                ns.Api.SafeAPI.Print("Coexistence/Bridge 상태를 재초기화했습니다.")
            end
        elseif cmd == "setup" then
            ns.Features.SetupWizard:HandleCommand(string_lower(rest or ""))
        elseif cmd == "k" or cmd == "palette" or cmd == "search" then
            ns.Features.CommandPalette:Toggle(rest)
        elseif cmd == "mail" then
            local mSub, mRest = string_match(rest or "", "^(%S+)%s*(.*)$")
            mSub = mSub and string_lower(mSub) or ""
            if mSub == "route" then
                ns.Features.MailboxModule:HandleRouteCommand(mRest)
            elseif mSub == "send" then
                ns.Features.MailboxModule:SendNextAltBatch()
            else
                ns.Features.MailboxModule:CollectAllSafe()
            end
        elseif cmd == "ranks" or cmd == "spellrank" or cmd == "rank" then
            if ns.Features.SpellRankAuditModule then
                ns.Features.SpellRankAuditModule:HandleCommand(string_lower(rest or ""))
            end
        elseif cmd == "track" then
            ns.Features.TrackingSwitcher:HandleCommand(rest)
        elseif cmd == "fish" then
            ns.Features.FishingCardHud:HandleCommand(rest)
        elseif cmd == "gold" or cmd == "money" then
            if ns.Features.GoldGuidePage and type(ns.Features.GoldGuidePage.OpenGuide) == "function" then
                local gArg = string_lower(string_match(rest or "", "^(%S+)") or "")
                if gArg == "fish" or gArg == "물고기" then
                    ns.Features.GoldGuidePage:OpenGuide("fish")
                elseif gArg == "mat" or gArg == "mats" or gArg == "materials" or gArg == "재료" then
                    ns.Features.GoldGuidePage:OpenGuide("materials", "all")
                else
                    ns.Features.GoldGuidePage:OpenGuide("recommend")
                end
            end
        elseif cmd == "market" or cmd == "price" or cmd == "ah" then
            if ns.Features.ProfessionPage and type(ns.Features.ProfessionPage.OpenMarketRank) == "function" then
                local mArg1, mArg2 = string_match(rest or "", "^(%S+)%s*(%S*)")
                mArg1 = mArg1 and string_lower(mArg1) or ""
                mArg2 = mArg2 and string_lower(mArg2) or ""
                if mArg1 == "mat" or mArg1 == "mats" or mArg1 == "materials" or mArg1 == "재료" then
                    ns.Features.ProfessionPage:OpenMarketRank("materials", mArg2 ~= "" and mArg2 or "all")
                    ns.Features.ProfessionPage:PrintTopMarketSummary("materials")
                elseif mArg1 == "herb" or mArg1 == "ore" or mArg1 == "leather" or mArg1 == "cloth"
                    or mArg1 == "element" or mArg1 == "enchant" or mArg1 == "gem" or mArg1 == "food" or mArg1 == "reagent"
                then
                    ns.Features.ProfessionPage:OpenMarketRank("materials", mArg1)
                    ns.Features.ProfessionPage:PrintTopMarketSummary("materials")
                else
                    ns.Features.ProfessionPage:OpenMarketRank("fish")
                    ns.Features.ProfessionPage:PrintTopMarketSummary("fish")
                end
            end
        elseif cmd == "dock" then
            local ok, shown, reason = ns.Features.QuickDockHud:Toggle()
            if not ok then
                ns.Api.SafeAPI.Print("빠른 도구 바 설정을 변경할 수 없습니다 (" .. tostring(reason or "READ_ONLY") .. ").")
            else
                ns.Api.SafeAPI.Print(shown and "빠른 도구 바 표시 ON" or "빠른 도구 바 숨김 OFF")
            end
        elseif cmd == "consumes" or cmd == "consumables" or cmd == "소모품" then
            if ns.Features.ConsumablesBarHud then
                local cSub = string_lower(string_match(rest or "", "^(%S+)") or "")
                if cSub == "list" or cSub == "rec" or cSub == "추천" then
                    ns.Features.ConsumablesBarHud:PrintRecommendations()
                else
                    ns.Features.ConsumablesBarHud:Toggle()
                end
            end
        elseif cmd == "instances" or cmd == "lockout" or cmd == "인던" then
            if ns.Features.InstanceTrackerModule and type(ns.Features.InstanceTrackerModule.PrintStatus) == "function" then
                ns.Features.InstanceTrackerModule:PrintStatus()
            end
        elseif cmd == "wbuffs" or cmd == "wb" or cmd == "월드버프" then
            if ns.Features.WorldBuffModule and type(ns.Features.WorldBuffModule.PrintStatus) == "function" then
                ns.Features.WorldBuffModule:PrintStatus()
            end
        elseif cmd == "farmhud" or cmd == "채집허드" then
            if ns.Features.FishingPoolRadar and type(ns.Features.FishingPoolRadar.ToggleFarmHudOverlay) == "function" then
                ns.Features.FishingPoolRadar:ToggleFarmHudOverlay()
            end
        elseif cmd == "patch" or cmd == "패치노트" then
            if ns.Features.HomePage and type(ns.Features.HomePage.PrintPatchNotes) == "function" then
                ns.Features.HomePage:PrintPatchNotes()
            end
        elseif cmd == "quest" then
            local qSub, qArg = string_match(rest or "", "^(%S+)%s*(.*)$")
            qSub = qSub and string_lower(qSub) or ""
            if qSub == "focus" or qSub == "집중" then
                local qid = tonumber(qArg)
                if not qid then
                    local superID = ns.Api.SafeAPI.GetSuperTrackedQuestID()
                    qid = (type(superID) == "number" and superID > 0) and superID or nil
                end
                if ns.Features.QuestTrackerView and type(ns.Features.QuestTrackerView.ToggleFocusQuest) == "function" then
                    ns.Features.QuestTrackerView:ToggleFocusQuest(qid)
                end
            else
                ns.Api.SafeAPI.Print("사용법: /fs quest focus [퀘스트ID] (생략 시 현재 추적 퀘스트 집중 토글/해제)")
            end
        elseif cmd == "prep" or cmd == "도핑" then
            if ns.Features.RaidPrepHud then
                ns.Features.RaidPrepHud:HandleCommand(rest)
            end
        elseif cmd == "wish" or cmd == "wishlist" or cmd == "사냥" then
            if ns.Features.GearWishlistModule then
                ns.Features.GearWishlistModule:HandleCommand(rest)
            end
        elseif cmd == "brief" or cmd == "브리핑" then
            if ns.Features.DungeonBrowserPage then
                local bRole = string_lower(string_match(rest or "", "^(%S+)") or "all")
                ns.Features.DungeonBrowserPage:BroadcastBossBriefing(nil, bRole)
            end
        elseif cmd == "where" or cmd == "어디" then
            if ns.Features.PartyStatusHud and type(ns.Features.PartyStatusHud.PrintMemberWhereSummary) == "function" then
                ns.Features.PartyStatusHud:PrintMemberWhereSummary()
            end
        elseif cmd == "books" or cmd == "도서" then
            if ns.Features.LoreBooksModule then
                ns.Features.LoreBooksModule:HandleCommand(rest)
            end
        elseif cmd == "watchbar" or cmd == "재료바" then
            if ns.Features.BagWatchHud then
                ns.Features.BagWatchHud:HandleCommand(rest)
            end
        elseif cmd == "help" then
            ns.Api.SafeAPI.Print("허브 페이지: /fs [home|dungeons|bis|professions|goldguide|questguide|codex|partyfinder|utilities|ledger|fonts|settings|diagnostics|move|hud]")
            ns.Api.SafeAPI.Print("기능 커맨드: /fs [hud|k|prep|wish|brief|where|books|watchbar|chat|spam|raid|clickcast|boss|quickloot|watch|channel|greet|preset|cd|pg [clickcast]|party|ranks|consumes [list]|instances|wbuffs|farmhud|patch|quest focus|fish [rank]|gold [fish|mat]|market [fish|mat]|dock|setup|track|mail [route|send]|bridges|reset|gdkp|kw|train|farm|fav|profile|protect|cheap|layer|xp|pull|timer|clearway] · /fsdb · /way <x> <y> [이름]")
        else
            ns.UI.CommandHub:Toggle()
        end
    end

    _G.SLASH_FOREVERSUITE1 = "/fs"
    _G.SLASH_FOREVERSUITE2 = "/fs2"
    _G.SlashCmdList["FOREVERSUITE"] = HandleMainSlash
    _G.SlashCmdList["FOREVERSUITEV2"] = HandleMainSlash

    local function HandleWaySlash(raw)
        ns.Features.NavigationHud:HandleWaySlash(raw)
    end
    _G.SLASH_FOREVERSUITEWAY1 = "/way"
    _G.SLASH_FOREVERSUITEWAY2 = "/way2"
    _G.SlashCmdList["FOREVERSUITEWAY"] = HandleWaySlash
    _G.SlashCmdList["FOREVERSUITEWAYV2"] = HandleWaySlash

    local function HandleDbSlash(raw)
        local trimmed = string_match(tostring(raw or ""), "^%s*(.-)%s*$") or ""
        local sub, arg = string_match(trimmed, "^(%S+)%s*(.*)$")
        sub = sub and string_lower(sub) or ""
        arg = arg and string_lower(arg) or ""
        if sub == "restore" and arg == "v5" then
            local ok, reason = ns.Api.ProfileStore:RestoreV5()
            if ok then
                ns.Api.SafeAPI.Print("v5 백업 스냅샷으로 복원했습니다. /reload 로 반영하세요.")
            else
                ns.Api.SafeAPI.Print("복원 가능한 v5 백업이 없습니다 (" .. tostring(reason) .. ").")
            end
        elseif sub == "verify" or sub == "audit" then
            if ns.Features.DbIntegrityAuditor and type(ns.Features.DbIntegrityAuditor.RunLiveAudit) == "function" then
                local ok, res = ns.Features.DbIntegrityAuditor:RunLiveAudit()
                if ok then
                    ns.Features.DbIntegrityAuditor:PrintReport(res)
                else
                    ns.Api.SafeAPI.Print("DB 검증 보류 (" .. tostring(res) .. ") - 비전투 상태에서 다시 시도하세요.")
                end
            else
                ns.Api.SafeAPI.Print("DB 검증 모듈이 로드되지 않았습니다.")
            end
        else
            local ver = ns.Api.ProfileStore.db and ns.Api.ProfileStore.db.schemaVersion or "?"
            local dev = ns.Api.ProfileStore:GetDeviceKey()
            ns.Api.SafeAPI.Print("ForeverSuite DB 스키마 v" .. tostring(ver) .. " · 기기키=" .. tostring(dev) .. " · 명령: /fsdb verify | /fsdb restore v5")
        end
    end
    _G.SLASH_FOREVERSUITEDB1 = "/fsdb"
    _G.SlashCmdList["FOREVERSUITEDB"] = HandleDbSlash
    return true
end
