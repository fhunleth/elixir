# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Elixir Team
# SPDX-FileCopyrightText: 2012 Plataformatec

Code.require_file("../test_helper.exs", __DIR__)

defmodule IEx.ServerTest do
  use IEx.Case

  describe "options" do
    test "prefix" do
      assert capture_io(fn ->
               IEx.Server.run(prefix: "custom", dot_iex: "")
             end) =~ "custom(1)> "
    end

    test "env" do
      assert capture_iex("__ENV__.file", [], env: __ENV__) =~ "server_test.exs"
    end

    @tag :tmp_dir
    test "respawn resets bindings and reloads the configured startup file", %{tmp_dir: tmp_dir} do
      dot_iex = Path.join(tmp_dir, ".iex.exs")
      File.write!(dot_iex, "value = :from_startup")

      assert capture_iex("value = :overridden\nrespawn()\nvalue", [], dot_iex: dot_iex) =~
               ":from_startup"
    end
  end
end
