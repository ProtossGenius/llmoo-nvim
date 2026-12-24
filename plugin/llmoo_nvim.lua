if vim.g.loaded_llmoo_nvim == 1 then
  return
end
vim.g.loaded_llmoo_nvim = 1

vim.api.nvim_create_user_command('OomSyncUse', function(cmd_opts)
  require('llmoo_nvim').sync_use(0, {
    apply_conflict = cmd_opts.bang == true,
    force_prompt = true,
    notify_noop = true,
  })
end, {
  bang = true,
  desc = 'Sync @use("...") model header with fn arch via oom-lsp (! applies conflict immediately, keeps @use)',
})

vim.api.nvim_create_user_command('OomExpandUse', function(cmd_opts)
  require('llmoo_nvim').sync_use(0, {
    apply_conflict = cmd_opts.bang == true,
    force_prompt = true,
    notify_noop = true,
  })
end, {
  bang = true,
  desc = 'Alias for :OomSyncUse (syncs @use("...") with fn arch while keeping @use)',
})
