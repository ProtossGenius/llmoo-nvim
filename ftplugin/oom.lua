vim.bo.commentstring = '// %s'
vim.bo.shiftwidth = 4
vim.bo.tabstop = 4
vim.bo.softtabstop = 4
vim.bo.expandtab = true

local ok_cmp, cmp = pcall(require, 'cmp')
if ok_cmp then
  local domain_label_map = {
    Operator = 'Op',
  }

  cmp.setup.buffer({
    completion = {
      keyword_length = 1,
    },
    sources = cmp.config.sources({
      { name = 'nvim_lsp', keyword_length = 1 },
      { name = 'luasnip', keyword_length = 2 },
    }, {
      {
        name = 'buffer',
        keyword_length = 2,
        option = {
          get_bufnrs = function()
            return { vim.api.nvim_get_current_buf() }
          end,
        },
      },
      { name = 'path', keyword_length = 1 },
    }),
    formatting = {
      fields = { 'abbr', 'kind', 'menu' },
      format = function(entry, vim_item)
        if entry.source.name == 'nvim_lsp' then
          local item = entry.completion_item or {}
          local domain_label = (item.data and item.data.oomTypeLabel)
            or (item.labelDetails and item.labelDetails.description)

          if type(domain_label) == 'string' and domain_label ~= '' then
            domain_label = domain_label_map[domain_label] or domain_label
            vim_item.kind = '[' .. domain_label .. ']'
          end

          local detail = item.detail
          if (not detail or detail == '') and item.labelDetails and item.labelDetails.detail then
            detail = vim.trim(item.labelDetails.detail)
          end
          if type(detail) == 'string' and type(domain_label) == 'string' and domain_label ~= '' then
            local raw_label = (item.data and item.data.oomTypeLabel) or domain_label
            local prefix = raw_label .. ' · '
            if detail:sub(1, #prefix) == prefix then
              detail = detail:sub(#prefix + 1)
            end
          end
          if type(detail) == 'string' and detail ~= '' and detail ~= domain_label then
            if #detail > 48 then
              detail = detail:sub(1, 45) .. '...'
            end
            vim_item.menu = detail
          else
            vim_item.menu = '[oom-lsp]'
          end
        else
          local source_labels = {
            luasnip = '[Snippet]',
            buffer = '[Buffer]',
            path = '[Path]',
          }
          vim_item.menu = source_labels[entry.source.name] or ('[' .. entry.source.name .. ']')
        end
        return vim_item
      end,
    },
  })
end
