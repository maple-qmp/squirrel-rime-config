-- 通讯录姓名与电话号码本地翻译器
-- 数据源：~/Library/Rime/contacts_private.tsv（chmod 600，仅本地存储）
-- 触发方式：
--   1. 打人名：输入联系人姓名全拼（如 zhangsan）自动出现在候选中
--   2. 查电话：输入 dh + 姓名全拼 / 拼音前缀 / 首字母（如 dhzhangsan、dhzhang、dhzs）

local M = {}

local function split_tabs(line)
    local fields = {}
    local start = 1
    while true do
        local pos = line:find("\t", start, true)
        if not pos then
            table.insert(fields, line:sub(start))
            break
        end
        table.insert(fields, line:sub(start, pos - 1))
        start = pos + 1
    end
    return fields
end

function M.init(env)
    M.names_by_full = {}
    M.phones = {}

    local user_dir = rime_api and rime_api.get_user_data_dir and rime_api.get_user_data_dir() or ""
    if user_dir == "" then
        return
    end
    local path = user_dir .. "/contacts_private.tsv"
    local f = io.open(path, "r")
    if not f then
        return
    end
    for line in f:lines() do
        if #line > 0 then
            local cols = split_tabs(line)
            local kind = cols[1]
            if kind == "N" and cols[2] and cols[3] then
                local name, full = cols[2], cols[3]
                if not M.names_by_full[full] then
                    M.names_by_full[full] = {}
                end
                table.insert(M.names_by_full[full], name)
            elseif kind == "P" and cols[2] and cols[3] and cols[5] then
                table.insert(M.phones, {
                    name = cols[2],
                    full = cols[3],
                    initials = cols[4] or "",
                    phone = cols[5],
                    label = cols[6] or "",
                })
            end
        end
    end
    f:close()
end

function M.func(input, seg, env)
    if not seg:has_tag("abc") then
        return
    end
    local lower = input:lower()

    -- 1. 电话号码查询：dh + 姓名全拼 / 首字母 / 前缀
    if #lower >= 3 and lower:sub(1, 2) == "dh" then
        local q = lower:sub(3)
        local exact_full = {}
        local exact_init = {}
        local prefix_full = {}
        local prefix_init = {}

        for _, item in ipairs(M.phones) do
            if item.full == q then
                table.insert(exact_full, item)
            elseif item.initials == q then
                table.insert(exact_init, item)
            elseif #q >= 2 and item.full:sub(1, #q) == q then
                table.insert(prefix_full, item)
            elseif #q >= 2 and item.initials:sub(1, #q) == q then
                table.insert(prefix_init, item)
            end
        end

        local yielded = 0
        local seen = {}
        local buckets = {
            { list = exact_full, quality = 120 },
            { list = exact_init, quality = 110 },
            { list = prefix_full, quality = 100 },
            { list = prefix_init, quality = 90 },
        }
        for _, b in ipairs(buckets) do
            for _, item in ipairs(b.list) do
                local key = item.phone .. "|" .. item.name
                if not seen[key] then
                    seen[key] = true
                    local comment = item.label ~= "" and ("〔" .. item.name .. "·" .. item.label .. "〕")
                        or ("〔" .. item.name .. "〕")
                    local cand = Candidate("contact_phone", seg.start, seg._end, item.phone, comment)
                    cand.quality = b.quality
                    yield(cand)
                    yielded = yielded + 1
                    if yielded >= 15 then
                        return
                    end
                end
            end
        end
    end

    -- 2. 联系人姓名精确全拼匹配
    local names = M.names_by_full[lower]
    if names then
        for _, name in ipairs(names) do
            local cand = Candidate("contact_name", seg.start, seg._end, name, "")
            cand.quality = 1.5
            yield(cand)
        end
    end
end

return M
