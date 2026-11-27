# frozen_string_literal: true

require 'spec_helper'

describe Grover::Processor do
  subject(:processor) { described_class.new Dir.pwd }

  describe '#convert' do
    subject(:convert) { processor.convert method, url_or_html, options }

    let(:url_or_html) { 'http://localhost:4567' }
    let(:options) { {} }
    let(:date) do
      # New version of Chromium (v93) that comes with v10.2.0 of puppeteer uses a different date format
      date_format =
        if puppeteer_version_on_or_after?('10.2.0')
          # AU locale uses a different date format
          locale == 'en_AU.UTF-8' ? '%-d/%m/%Y, %-k:%M' : '%-m/%-d/%y, %-l:%M %p'
        else
          '%-m/%-d/%Y'
        end
      Time.now.strftime date_format
    end
    let(:protocol) { puppeteer_version_on_or_after?('21') ? 'https' : 'http' }
    let(:locale) { `locale`[/LC_TIME="([^"]+)"/, 1] || 'en_US.UTF-8' }

    shared_examples 'assigns @debug_output' do
      context 'when DEBUG option is not set' do
        it 'does not assign @debug_output' do
          expect do
            convert
          end.not_to change { processor.instance_variable_get :@debug_output }.from nil
        end
      end

      context 'when DEBUG option is set' do
        let(:timestamp_regex) { '20\d{2}\-\d{2}\-\d{2}T\d{2}:\d{2}:\d{2}.\d{3}Z' }

        before do
          allow(Grover.configuration).to(
            receive(:node_env_vars).
              and_return('DEBUG' => 'puppeteer:*,-puppeteer:protocol:*')
          )
        end

        it 'assigns @debug_output to include DevTools protocol traffic' do
          convert
          debug_output = processor.instance_variable_get :@debug_output
          expect(debug_output).to be_an Array
          expect(debug_output.length).to eq 3

          sandbox_args = ENV['GROVER_NO_SANDBOX'] == 'true' ? '--no-sandbox --disable-setuid-sandbox ' : ''
          puppeteer_version = ENV.fetch('PUPPETEER_VERSION', '')
          env_args = puppeteer_version == '' ? '' : " PUPPETEER_VERSION: '#{puppeteer_version}' "

          expect(debug_output[0]).to match Regexp.new(<<~REGEX.delete("\n"))
            \\A#{timestamp_regex.gsub('\\', '\\\\')} puppeteer:browsers:launcher Launching .*chrome.*
             about:blank #{sandbox_args}--remote-debugging-port=0
             \\{ detached: true, env: \\{#{env_args}\\}, stdio: \\[ 'pipe', '(pipe|ignore)', 'pipe' \\] \\}\\z
          REGEX
          expect(debug_output[1]).to match(/\A#{timestamp_regex} puppeteer:browsers:launcher Launched \d{2,6}\z/)
          expect(debug_output[2]).to(
            match(/\A#{timestamp_regex} puppeteer:browsers:launcher Browser process \d{2,6} onExit\z/)
          )
        end
      end
    end

    context 'when converting to PDF' do
      let(:method) { :pdf }

      let(:pdf_reader) { PDF::Reader.new pdf_io }
      let(:pdf_io) { StringIO.new convert }
      let(:pdf_text_content) { Grover::Utils.squish(pdf_reader.pages.first.text) }
      let(:large_text) { '<style>.text { font-size: 14px; }</style>' }
      let(:default_header) { Grover::DEFAULT_HEADER_TEMPLATE }
      let(:basic_header_footer_options) do
        {
          'displayHeaderFooter' => true,
          'displayUrl' => "#{protocol}://www.example.net/foo/bar",
          'margin' => {
            'top' => '1in',
            'bottom' => '1in'
          }
        }
      end

      it 'cleans up the worker process' do
        expect { convert }.not_to(change { `ps | grep node | grep -v 'grep node' | wc -l` })
      end

      it_behaves_like 'assigns @debug_output'

      context 'when passing through a valid URL' do
        let(:url_or_html) { 'http://localhost:4567' }

        it { is_expected.to start_with "%PDF-1.4\n" }
        it { expect(pdf_reader.page_count).to eq 1 }
        it { expect(pdf_text_content).to include "I'm Feeling Grovery" }
      end

      context 'when passing through an invalid URL' do
        let(:url_or_html) { 'https://fake.invalid' }

        it 'raises a JavaScript error warning that the URL could not be resolved' do
          expect do
            convert
          end.to raise_error Grover::JavaScript::Error, %r{net::ERR_NAME_NOT_RESOLVED at https://fake.invalid}
        end
      end

      context 'when passing through a valid file URL' do
        let(:url_or_html) { "file://#{fixture_path('test.html')}" }
        let(:options) { { 'allowFileUri' => true } }

        it { is_expected.to start_with "%PDF-1.4\n" }
        it { expect(pdf_reader.page_count).to eq 1 }
        it { expect(pdf_text_content).to include 'Hello World!' }
      end

      context 'when passing through an invalid file URL' do
        let(:url_or_html) { 'file:///fake/invalid.html' }
        let(:options) { { 'allowFileUri' => true } }

        it 'raises a JavaScript error that the file could not be found' do
          expect do
            convert
          end.to raise_error Grover::JavaScript::Error, %r{net::ERR_FILE_NOT_FOUND at file:///fake/invalid.html}
        end
      end

      context 'when passing a file URL and allow_file_uri is disabled' do
        let(:url_or_html) { "file://#{fixture_path('test.html')}" }

        it { is_expected.to start_with "%PDF-1.4\n" }
        it { expect(pdf_reader.page_count).to eq 1 }
        it { expect(pdf_text_content).not_to include 'Hello World!' }
        it { expect(pdf_text_content).to include "file://#{fixture_path('test.html')}" }
      end

      context 'when passing through an empty string' do
        let(:url_or_html) { '' }

        it { is_expected.to start_with "%PDF-1.4\n" }
        it { expect(pdf_reader.page_count).to eq 1 }
        it { expect(pdf_text_content).to eq '' }
      end

      context 'when passing through content that contains unicode line/paragraph separators' do
        let(:url_or_html) { "This content contains unicode line \u2028 and paragraph \u2029 separators" }

        it { is_expected.to start_with "%PDF-1.4\n" }
        it { expect(pdf_reader.page_count).to eq 1 }
        it { expect(pdf_text_content).to eq 'This content contains unicode line and paragraph separators' }
      end

      context 'when puppeteer / puppeteer-core package is not installed' do
        # Temporarily move the node puppeteer folder
        before do
          FileUtils.move 'node_modules/puppeteer', 'node_modules/puppeteer_temp'
          if puppeteer_version_on_or_after? '18.0.0'
            FileUtils.move 'node_modules/puppeteer-core', 'node_modules/puppeteer-core_temp'
          end
        end

        after do
          FileUtils.move 'node_modules/puppeteer_temp', 'node_modules/puppeteer'
          if puppeteer_version_on_or_after? '18.0.0'
            FileUtils.move 'node_modules/puppeteer-core_temp', 'node_modules/puppeteer-core'
          end
        end

        it 'raises a DependencyError' do
          expect { convert }.to raise_error Grover::DependencyError, Grover::Utils.squish(<<~ERROR)
            Cannot find module 'puppeteer'.
            The module was found in '#{Dir.pwd}/package.json' however, please run 'npm install' from '#{Dir.pwd}'
          ERROR
        end

        context 'when puppeteer package is not in package.json' do
          before do
            FileUtils.copy 'package.json', 'package.json.tmp'
            File.write('package.json', File.open('package.json') { |f| f.read.gsub('"puppeteer"', '"puppeteer-tmp"') })
          end

          after { FileUtils.move 'package.json.tmp', 'package.json' }

          it 'raises a DependencyError' do
            expect { convert }.to raise_error Grover::DependencyError, Grover::Utils.squish(<<~ERROR)
              Cannot find module 'puppeteer'.
              You need to add it to '#{Dir.pwd}/package.json' and run 'npm install'
            ERROR
          end
        end
      end

      context 'when passing environment variables to the Node process through configuration' do
        before { allow(Grover.configuration).to receive(:node_env_vars).and_return 'FOO' => 'bar' }

        it 'passes the environment variables to the Node process' do
          expect(Open3).to receive(:popen3).with({ 'FOO' => 'bar' }, any_args).and_call_original

          convert
        end
      end

      if puppeteer_version_on_or_after? '18.0.0'
        context 'when only the puppeteer-core package is installed', :remote_browser do
          before { FileUtils.move 'node_modules/puppeteer', 'node_modules/puppeteer_temp' }
          after { FileUtils.move 'node_modules/puppeteer_temp', 'node_modules/puppeteer' }

          let(:options) { { 'browserWsEndpoint' => browser_ws_endpoint } }
          let(:browser_ws_endpoint) { 'ws://localhost:3000/' }
          let(:url_or_html) { '<html><body style="background-color: blue">puppeteer-core works!</body></html>' }

          it { expect { convert }.not_to raise_error }
          it { expect(pdf_text_content).to eq 'puppeteer-core works!' }
        end
      end

      context 'when stubbing the call to the Node processor' do
        let(:stdin) { instance_double IO }
        let(:stdout) { instance_double IO }
        let(:stderr) { instance_double IO }
        let(:wait_thr) { instance_double Process::Waiter }

        before do
          allow(Open3).to(
            receive(:popen3).
              with({}, 'node', File.expand_path(File.join(__dir__,
                                                          '../../lib/grover/js/processor.cjs')), chdir: Dir.pwd).
              and_return([stdin, stdout, stderr, wait_thr])
          )

          allow(stdin).to receive(:close)
          allow(stdout).to receive(:close)
          allow(stderr).to receive(:close)
          allow(wait_thr).to receive(:join)
        end

        context 'when first call to gets on stdout returns nil' do
          before do
            allow(stdout).to receive(:gets).and_return nil
            allow(stderr).to receive(:read).and_return 'The reason the worker failed'
          end

          it 'raises an Error' do
            expect { convert }.to raise_error Grover::Error, <<~ERROR.strip
              Failed to instantiate worker process:
              The reason the worker failed
            ERROR
          end
        end

        context 'when first call to gets on stdout succeeds but second returns nil' do
          before do
            allow(stdin).to receive(:puts).with(any_args)

            allow(stdout).to receive(:gets).and_return '["ok"]', nil
            allow(stdin).to receive(:puts).with '["pdf","http://google.com",{}]'
            allow(stderr).to receive(:read).and_return 'The reason the worker failed'
          end

          it 'raises an Error' do
            expect { convert }.to raise_error Grover::Error, <<~ERROR.strip
              Worker process failed:
              The reason the worker failed
            ERROR
          end
        end

        context 'when first call to gets on stdout succeeds but second returns an error' do
          before do
            allow(stdout).to receive(:gets).and_return '["ok"]', '["err","Some unknown thing happened"]'
            allow(stdin).to receive(:puts).with '["pdf","http://localhost:4567",{}]'
            allow(stderr).to receive(:read).and_return 'The reason the worker failed'
          end

          it 'raises a JavaScript UnknownError' do
            expect { convert }.to raise_error Grover::JavaScript::UnknownError, 'Some unknown thing happened'
          end
        end

        context 'when the call to launch Node raises an error' do
          it 'raises the error' do
            expect(Open3).to receive(:popen3).and_raise Errno::ENOENT, 'node'

            expect { convert }.to raise_error Errno::ENOENT, 'No such file or directory - node'
          end
        end

        context 'when the worker returns an invalid response' do
          before do
            allow(stdout).to receive(:gets).and_return '["ok"]', '["ok",invalid_response]'
            allow(stdin).to receive(:puts).with '["pdf","http://localhost:4567",{}]'
          end

          it 'raises an Error' do
            expect { convert }.to raise_error Grover::Error, 'Malformed worker response'
          end
        end
      end

      context 'when passing through HTML' do
        let(:url_or_html) { '<html><body><h1>Hey there</h1></body></html>' }

        it { is_expected.to start_with "%PDF-1.4\n" }
        it { expect(pdf_reader.page_count).to eq 1 }
        it { expect(pdf_text_content).to eq 'Hey there' }
      end

      context 'when passing through options to Grover' do
        let(:url_or_html) { '<html><head><title>Paaage</title></head><body><h1>Hey there</h1></body></html>' }

        context 'when options includes A4 page format' do
          let(:options) { { format: 'A4' } }
          let(:media_box) do
            if puppeteer_version_on_or_after?('23.3.1')
              [0, 0, 595.91998, 841.91998]
            elsif puppeteer_version_on_or_after?('21')
              [0, 0, 595.91998, 842.88]
            else
              [0, 0, 594.95996, 841.91998]
            end
          end

          it { expect(pdf_reader.pages.first.attributes).to include(MediaBox: media_box) }
        end

        context 'when options includes Letter page format' do
          let(:options) { { format: 'Letter' } }

          it { expect(pdf_reader.pages.first.attributes).to include(MediaBox: [0, 0, 612, 792]) }
        end

        context 'when the page contains a line starting with `http`' do
          let(:options) do
            basic_header_footer_options.merge(
              'headerTemplate' => large_text,
              'footerTemplate' => "#{large_text}<div class='text'>Footer content</div>"
            )
          end
          let(:url_or_html) do
            <<~HTML
              <html>
                <body>
                  <h1>Hey there</h1>
              http://example.com
                </body>
              </html>
            HTML
          end

          it { expect(pdf_text_content).to eq 'Hey there http://example.com Footer content' }
        end

        context 'when the options disable display of header/footer' do
          let(:options) do
            basic_header_footer_options.
              merge('headerTemplate' => 'We dont expect to see this...', 'displayHeaderFooter' => false)
          end

          it { expect(pdf_text_content).to eq 'Hey there' }
        end

        context 'when the options include invalid values' do
          let(:options) { basic_header_footer_options.merge('margin' => { 'top' => 'totes-invalid' }) }

          it do
            expect do
              convert
            end.to raise_error Grover::JavaScript::Error, /Failed to parse parameter value: totes-invalid/
          end
        end

        context 'when options include header and footer enabled' do
          let(:options) { basic_header_footer_options.merge('headerTemplate' => "#{large_text}#{default_header}") }

          it { expect(pdf_text_content).to eq "#{date} Paaage Hey there #{protocol}://www.example.net/foo/bar 1/1" }
        end

        context 'when options override header template' do
          let(:options) do
            basic_header_footer_options.merge('headerTemplate' => "#{large_text}<div class='text'>Excellente</div>")
          end

          it { expect(pdf_text_content).to eq "Excellente Hey there #{protocol}://www.example.net/foo/bar 1/1" }
        end

        context 'when header template includes the display url marker' do
          let(:options) do
            basic_header_footer_options.merge(
              'headerTemplate' => "#{large_text}<div class='text'>abc<span class='url'></span>def</div>"
            )
          end

          it do
            expect(pdf_text_content).to(
              eq("abc#{protocol}://www.example.net/foo/bardef Hey there #{protocol}://www.example.net/foo/bar 1/1")
            )
          end
        end

        context 'when options override footer template' do
          let(:options) { basic_header_footer_options.merge('footerTemplate' => footer_template) }
          let(:footer_template) { "#{large_text}<div class='text'>great <span class='url'></span> page</div>" }

          it do
            expect(pdf_text_content).to eq "#{date} Paaage Hey there great #{protocol}://www.example.net/foo/bar page"
          end

          context 'when template contains quotes' do
            let(:footer_template) { %(<div class='text'>Footer with "quotes" in it</div>) }

            it { expect(pdf_text_content).to include('Hey there Footer with "quotes" in it') }
          end
        end

        context 'when displayUrl option is not provided' do
          let(:options) { basic_header_footer_options.tap { |hash| hash.delete('displayUrl') } }
          let(:protocol) { puppeteer_version_on_or_after?('22') ? 'https' : 'http' }

          it 'uses the default `example.com` for the footer URL' do
            expect(pdf_text_content).to eq "#{date} Paaage Hey there #{protocol}://example.com/ 1/1"
          end
        end

        context 'when passing through launch params' do
          let(:options) { { 'launchArgs' => launch_args } }
          let(:launch_args) { [] }
          let(:url_or_html) do
            <<-HTML
              <html>
                #{head}
                <body>
                  Speech recognition is <span id="test" />
                  <script type="text/javascript">
                    var speechSupported = "webkitSpeechRecognition" in window;
                    document.getElementById("test").innerHTML = speechSupported ? "supported" : "not supported"
                  </script>
                </body>
              </html>
            HTML
          end
          let(:head) { '' }

          it { expect(pdf_text_content).to eq 'Speech recognition is supported' }

          context 'when launch params specify disabling the speech API' do
            let(:launch_args) { ['--disable-speech-api'] }

            it { expect(pdf_text_content).to eq 'Speech recognition is not supported' }
          end
        end

        context 'when passing through waitUntil option' do
          let(:url_or_html) do
            <<-HTML
              <html>
                <body>
                  Delayed JavaScript <span id="test">did not run</span>
                  <script type="text/javascript">
                    setTimeout(function() { document.getElementById("test").innerHTML = "ran"; }, 250);
                  </script>
                </body>
              </html>
            HTML
          end

          it { expect(pdf_text_content).to eq 'Delayed JavaScript ran' }

          context 'when setting waitUntil option to load' do
            let(:options) { { 'waitUntil' => 'load' } }

            it { expect(pdf_text_content).to eq 'Delayed JavaScript did not run' }
          end
        end

        context 'when options include executablePath' do
          let(:options) { { 'executablePath' => '/totes/invalid/path' } }
          let(:error_message) do
            if puppeteer_version_on_or_after? '22.6.3'
              'Browser was not found at the configured executablePath (/totes/invalid/path)'
            else
              %r{Failed to launch (chrome|the browser process)! spawn /totes/invalid/path}
            end
          end

          it do
            expect do
              convert
            end.to raise_error Grover::JavaScript::Error, error_message
          end
        end

        context 'when requesting a URI requiring basic authentication' do
          let(:url_or_html) { 'http://localhost:4567/auth' }

          if puppeteer_version_on_or_after? '22'
            it do
              expect { convert }.to raise_error Grover::JavaScript::Error,
                                                'net::ERR_INVALID_AUTH_CREDENTIALS at http://localhost:4567/auth'
            end
          else
            it { expect(pdf_text_content).to eq 'Unauthorized access You are denied access to this resource.' }
          end

          context 'when passing through `username` and `password` options' do
            let(:options) { { username: 'guest', password: 'guest' } }

            it { expect(pdf_text_content).to eq 'Your browser made it!' }
          end
        end

        context 'when passing through cookies option' do
          let(:url_or_html) { 'http://localhost:4567/cookie_renderer' }
          let(:options) do
            {
              'cookies' => [
                {
                  'name' => 'grover-test',
                  'value' => 'nom nom nom',
                  'domain' => 'localhost:4567'
                },
                { 'name' => 'other-domain', 'value' => 'should not display', 'domain' => 'example.com' },
                { 'name' => 'escaped', 'value' => '%26%3D%3D', 'domain' => 'localhost:4567' }
              ]
            }
          end

          it { expect(pdf_text_content).to include 'Request contained 2 cookies' }
          it { expect(pdf_text_content).to include '1. grover-test nom nom nom' }
          it { expect(pdf_text_content).to include '2. escaped &==' }
        end

        context 'when passing through extra HTTP headers' do
          let(:url_or_html) { 'http://localhost:4567/headers' }
          let(:options) { { 'extraHTTPHeaders' => { 'grover-test' => 'yes it is' } } }

          it { expect(pdf_text_content).to match(/Request contained \d+ headers/) }
          it { expect(pdf_text_content).to include '1. host localhost:4567' }
          it { expect(pdf_text_content).to match(/\d{1,2}\. grover-test yes it is/) }
        end

        context 'when overloading the user agent' do
          let(:url_or_html) { 'http://localhost:4567/headers' }
          let(:options) { { 'userAgent' => 'Grover user agent' } }

          it { expect(pdf_text_content).to match(/Request contained \d+ headers/) }
          it { expect(pdf_text_content).to include '1. host localhost:4567' }
          it { expect(pdf_text_content).to match(/[45]\. user-agent Grover user agent/) }
        end
      end

      context 'when passing through launch params to remote browser', :remote_browser do
        let(:options) { { 'browserWsEndpoint' => browser_ws_endpoint } }
        let(:browser_ws_endpoint) { 'ws://localhost:3000/' }
        let(:url_or_html) do
          <<-HTML
            <html>
              <body>
                Speech recognition is <span id="test" />
                <script type="text/javascript">
                  var speechSupported = "webkitSpeechRecognition" in window;
                  document.getElementById("test").innerHTML = speechSupported ? "supported" : "not supported"
                </script>
              </body>
            </html>
          HTML
        end

        it { expect(pdf_text_content).to eq 'Speech recognition is supported' }

        context 'when WS endpoint param specifies disabling the speech API' do
          let(:browser_ws_endpoint) { 'ws://localhost:3000/?--disable-speech-api' }

          it { expect(pdf_text_content).to eq 'Speech recognition is not supported' }
        end
      end

      context 'when using a persistent remote browser, sessions are isolated between requests' do
        let(:url_or_html) do
          '<html><body><script>document.write(document.cookie || "no cookies")</script></body></html>'
        end
        let(:launch_args) { ENV['GROVER_NO_SANDBOX'] == 'true' ? '["--no-sandbox","--disable-setuid-sandbox"]' : '[]' }
        let(:chrome_io) do
          # Launch a persistent Chrome instance and get its WS endpoint. We own this browser,
          # so cookies in the default context persist across connections.
          IO.popen(['node', '-e', <<~JS], err: File::NULL)
            const puppeteer = require('puppeteer');
            puppeteer.launch({ args: #{launch_args} }).then(browser => {
              process.stdout.write(browser.wsEndpoint() + '\\n');
              process.on('SIGTERM', () => browser.close().then(() => process.exit(0)));
            });
          JS
        end
        let(:browser_ws_endpoint) { chrome_io.gets.strip }

        after do
          # Clean up the Chrome instance and IO
          begin
            Process.kill('TERM', chrome_io.pid)
          rescue StandardError
            nil
          end
          begin
            chrome_io.close
          rescue StandardError
            nil
          end
        end

        it 'does not leak cookies from one request into the next' do
          # First request sets a cookie via evaluateOnNewDocument (runs in the page JS context
          # before the page's own scripts, works in both default and incognito contexts)
          first_result = processor.convert(
            method, url_or_html,
            'browserWsEndpoint' => browser_ws_endpoint,
            'evaluateOnNewDocument' => "document.cookie = 'session-secret=abc123'"
          )
          first_text = Grover::Utils.squish(PDF::Reader.new(StringIO.new(first_result)).pages.first.text)
          expect(first_text).to include 'session-secret=abc123'

          # Second request — the cookie from request 1 must not be visible
          result = processor.convert method, url_or_html, 'browserWsEndpoint' => browser_ws_endpoint
          text = Grover::Utils.squish(PDF::Reader.new(StringIO.new(result)).pages.first.text)
          expect(text).to eq 'no cookies'
        end
      end

      unless linux_system? # It looks like the way a connection failure is handled is different on Linux systems
        context 'when passing through WS launch params without a remote browser' do
          let(:options) { { 'browserWsEndpoint' => 'ws://localhost:3000/' } }
          let(:url_or_html) { '<html><body>WS endpoint doesnt exist</body></html>' }

          it 'raises a WsConnectFailedError' do
            expect { convert }.to raise_error Grover::JavaScript::WsConnectFailedError,
                                              'Failed to connect to browser WS endpoint: ws://localhost:3000/'
          end
        end
      end

      context 'when HTML includes screen only content' do
        let(:url_or_html) do
          <<-HTML
            <html>
              <head>
                <style>
                  @media not screen {
                    .screen-only { display: none }
                  }
                </style>
              </head>
              <body>
                <h1>Hey there</h1>
                <div class="screen-only">This should only display for screen media</div>
              </body>
            </html>
          HTML
        end

        it { expect(pdf_text_content).to eq 'Hey there' }

        context 'with emulateMedia set to `screen`' do
          let(:options) { { 'emulateMedia' => 'screen' } }

          it { expect(pdf_text_content).to eq 'Hey there This should only display for screen media' }
        end
      end

      # Only test `emulateMediaFeatures` if the Puppeteer supports it
      if puppeteer_version_on_or_after? '2.0.0'
        context 'when the browser timezone is rendered' do
          let(:url_or_html) do
            <<-HTML
              <html>
                <body>
                  Timezone offset is
                  <div id="timezone"></div>
                  <script>document.getElementById("timezone").innerHTML = new Date().getTimezoneOffset();</script>
                </body>
              </html>
            HTML
          end

          it { expect(pdf_text_content).to eq "Timezone offset is #{Time.now.utc_offset / -60}" }

          context 'when timezone is overridden with Brisbane' do
            let(:options) { { 'timezone' => 'Australia/Brisbane' } }

            it { expect(pdf_text_content).to eq 'Timezone offset is -600' }
          end

          context 'when timezone is overridden with Dhaka' do
            let(:options) { { 'timezone' => 'Asia/Dhaka' } }

            it { expect(pdf_text_content).to eq 'Timezone offset is -360' }
          end
        end
      end

      context 'when evaluateOnNewDocument option is specified' do
        let(:url_or_html) do
          <<-HTML
            <html>
              <body>
                Evaluate on new doc <span id="test">did not run</span>
                <script type="text/javascript">
                  document.getElementById("test").innerHTML = window.preEvalContent;
                </script>
              </body>
            </html>
          HTML
        end
        let(:options) { { 'evaluateOnNewDocument' => 'window.preEvalContent = "ran!"' } }

        it { expect(pdf_text_content).to eq 'Evaluate on new doc ran!' }
      end

      context 'when evaluate option is specified' do
        let(:url_or_html) { '<html><body></body></html>' }
        let(:options) { basic_header_footer_options.merge('executeScript' => script) }
        let(:script) { 'document.getElementsByTagName("body")[0].innerText = "Some evaluated content"' }

        it { expect(pdf_text_content).to eq "#{date} Some evaluated content #{protocol}://www.example.net/foo/bar 1/1" }
      end

      context 'when waitForSelector option is specified' do
        let(:url_or_html) do
          <<-HTML
            <html>
              <body></body>

              <script>
                setTimeout(function() {
                  document.body.innerHTML = '<h1>Hey there</h1>';
                }, 100);
              </script>
            </html>
          HTML
        end
        let(:options) { basic_header_footer_options.merge('waitForSelector' => 'h1') }

        it { expect(pdf_text_content).to eq "#{date} Hey there #{protocol}://www.example.net/foo/bar 1/1" }
      end

      context 'when waitForFunction option is specified' do
        let(:url_or_html) do
          <<-HTML
            <html>
              <body></body>

              <script>
                var doneProcessing = false

                setTimeout(function() {
                  doneProcessing = true
                  document.body.innerHTML = '<h1 id="test">Hey there</h1>';
                }, 100);
              </script>
            </html>
          HTML
        end
        let(:options) do
          basic_header_footer_options.merge(
            'waitForFunction' => 'doneProcessing === true'
          )
        end

        it { expect(pdf_text_content).to eq "#{date} Hey there #{protocol}://www.example.net/foo/bar 1/1" }
      end

      context 'when waitForFunction option is specified with options' do
        let(:url_or_html) do
          <<-HTML
            <html>
              <body></body>

              <script>
                var doneProcessing = false

                function startProcessing() {
                  setTimeout(function() {
                    doneProcessing = true
                    document.body.innerHTML = '<p>Hello, world!</p>';
                  }, 500);
                }
              </script>
            </html>
          HTML
        end
        let(:wait_function_timeout) { 1000 }
        let(:options) do
          basic_header_footer_options.merge(
            'executeScript' => 'startProcessing()',
            'waitForFunction' => 'doneProcessing === true',
            'waitForFunctionOptions' => { 'polling' => 50, 'timeout' => wait_function_timeout }
          )
        end

        it { expect(pdf_text_content).to eq "#{date} Hello, world! #{protocol}://www.example.net/foo/bar 1/1" }

        context 'when waiting for function takes too long' do
          let(:wait_function_timeout) { 100 }
          let(:timeout_error_regex) do
            puppeteer_version_on_or_after?('18.0.0') ? /Waiting failed: 100ms exceeded/ : /waiting for function failed/
          end

          it 'raises a JavaScript error if waitForFunction fails' do
            expect do
              pdf_text_content
            end.to raise_error Grover::JavaScript::TimeoutError, timeout_error_regex
          end
        end
      end

      context 'when raise on request failure option is specified' do
        let(:options) do
          basic_header_footer_options.
            merge('raiseOnRequestFailure' => true, 'allowLocalNetworkAccess' => allow_local_network_access)
        end
        let(:allow_local_network_access) { true }

        context 'when a failure occurs it raises an error' do
          let(:url_or_html) do
            <<-HTML
              <html>
                <head><link rel="icon" href="data:;base64,iVBORw0KGgo="></head>
                <body>
                  <img src="http://foo.bar/baz.img" />
                </body>
              </html>
            HTML
          end

          it do
            expect { convert }.to raise_error do |error|
              expect(error).to be_a Grover::JavaScript::RequestFailedError
              expect(error.message).to eq "net::ERR_NAME_NOT_RESOLVED at #{protocol}://foo.bar/baz.img"
              expect(error.error_details).to eq [{
                url: "#{protocol}://foo.bar/baz.img",
                reason: 'net::ERR_NAME_NOT_RESOLVED',
                message: "net::ERR_NAME_NOT_RESOLVED at #{protocol}://foo.bar/baz.img"
              }]
            end
          end
        end

        context 'when a 404 occurs it raises an error' do
          let(:url_or_html) do
            <<-HTML
              <html>
                <head><link rel="icon" href="data:;base64,iVBORw0KGgo="></head>
                <body>
                  <img src="https://google.com/404.jpg" />
                </body>
              </html>
            HTML
          end
          let(:error_details) do
            if puppeteer_version_on_or_after? '22.6.0'
              {
                url: 'https://google.com/404.jpg',
                reason: 'net::ERR_BLOCKED_BY_ORB',
                message: 'net::ERR_BLOCKED_BY_ORB at https://google.com/404.jpg'
              }
            else
              {
                url: 'https://google.com/404.jpg',
                status: 404,
                message: '404 https://google.com/404.jpg'
              }
            end
          end

          it do
            expect { convert }.to raise_error do |error|
              expect(error).to be_a Grover::JavaScript::RequestFailedError
              expect(error.message).to eq error_details[:message]
              expect(error.error_details).to eq [error_details]
            end
          end
        end

        context 'when a 304 occurs it does not raise an error' do
          let(:url_or_html) do
            <<-HTML
              <html>
                <head><link rel="icon" href="data:;base64,iVBORw0KGgo="></head>
                <body>
                  Hey there
                  <img src="http://127.0.0.1:4567/304" />
                </body>
              </html>
            HTML
          end

          it { expect(pdf_text_content).to include 'Hey there' }

          if puppeteer_version_on_or_after? '24.16.0'
            context 'when local network access is not allowed (default)' do
              let(:allow_local_network_access) { false }

              it 'raises a RequestFailedError' do
                expect { convert }.to(
                  raise_error(Grover::JavaScript::RequestFailedError, 'net::ERR_FAILED at http://127.0.0.1:4567/304')
                )
              end
            end
          end
        end

        context 'when assets have redirects PDFs are generated successfully' do
          it { expect(pdf_text_content).to match "#{date} I'm Feeling Grovery" }
        end

        context 'with images' do
          let(:url_or_html) do
            <<-HTML
              <html>
                <head><link rel='icon' href='data:;base64,iVBORw0KGgo='></head>
                <body>
                  <img src="http://127.0.0.1:4567/cat.png" />
                </body>
              </html>
            HTML
          end

          it do
            _, stream = pdf_reader.pages.first.xobjects.first
            expect(stream.hash[:Subtype]).to eq :Image
          end

          if puppeteer_version_on_or_after? '24.16.0'
            context 'when local network access is not allowed (default)' do
              let(:allow_local_network_access) { false }

              it 'raises a RequestFailedError' do
                expect { convert }.to(
                  raise_error(
                    Grover::JavaScript::RequestFailedError,
                    'net::ERR_FAILED at http://127.0.0.1:4567/cat.png'
                  )
                )
              end
            end
          end
        end
      end

      context 'when raise on JS error option is specified' do
        let(:options) { basic_header_footer_options.merge('raiseOnJSError' => raise_errors) }
        let(:raise_errors) { true }

        context 'when a failure occurs it raises an error' do
          let(:url_or_html) do
            <<-HTML
              <html>
                <head><link rel="icon" href="data:;base64,iVBORw0KGgo="></head>
                <body>
                  Success?
                  <script>Something went wrong</script>
                  <script>throw "Really wrong"</script>
                </body>
              </html>
            HTML
          end

          if puppeteer_version_on_or_after? '20.0.0'
            it do
              expect { convert }.to raise_error do |error|
                expect(error).to be_a Grover::JavaScript::PageRenderError
                expect(error.message).to eq "Unexpected identifier 'went'\nReally wrong"
                expect(error.error_details).to eq [
                  {
                    type: 'SyntaxError',
                    message: "Unexpected identifier 'went'"
                  },
                  {
                    type: 'Error',
                    message: 'Really wrong'
                  }
                ]
              end
            end
          else
            it do
              expect { convert }.to raise_error do |error|
                expect(error).to be_a Grover::JavaScript::PageRenderError
                expect(error.message).to eq "SyntaxError: Unexpected identifier 'went'\nReally wrong"
                expect(error.error_details).to eq [
                  {
                    type: 'Error',
                    message: "SyntaxError: Unexpected identifier 'went'"
                  },
                  {
                    type: 'Error',
                    message: 'Really wrong'
                  }
                ]
              end
            end
          end

          context 'when `raiseOnJSError` is disabled' do
            let(:raise_errors) { false }

            it { expect(pdf_text_content).to eq "#{date} Success? #{protocol}://www.example.net/foo/bar 1/1" }
          end
        end
      end

      context 'when waitForSelector option is specified with options' do
        let(:url_or_html) do
          <<-HTML
            <html>
              <body>
                <p id="loading">Loading</p>
              </body>

              <script>
                setTimeout(function() {
                  document.getElementById('loading').remove()
                }, 100);
              </script>
            </html>
          HTML
        end
        let(:options) do
          basic_header_footer_options.merge(
            'waitForSelector' => '#loading',
            'waitForSelectorOptions' => { 'hidden' => true }
          )
        end

        it { expect(pdf_text_content).to eq "#{date} #{protocol}://www.example.net/foo/bar 1/1" }
      end

      # Only test `waitForTimeout` if the Puppeteer supports it
      if puppeteer_version_on_or_after?('5.3.0') && puppeteer_version_on_or_before?('21.11.0')
        context 'when waitForTimeout option is specified' do
          let(:url_or_html) do
            <<-HTML
              <html>
                <head><link rel='icon' href='data:;base64,iVBORw0KGgo='></head>

                <body>
                  <p id="loading">Loading</p>
                  <p id="content" style="display: none">Loaded</p>
                </body>

                <script>
                  setTimeout(function() {
                    document.getElementById('loading').remove();
                    document.getElementById('content').style.display = 'block';
                  }, 100);
                </script>
              </html>
            HTML
          end
          let(:options) { { 'waitUntil' => 'load' } }

          it { expect(pdf_text_content).to eq 'Loading' }

          context 'when waiting for the content load timeout to occur' do
            let(:options) { { 'waitForTimeout' => 200, 'waitUntil' => 'load' } }

            it { expect(pdf_text_content).to eq 'Loaded' }
          end
        end
      end

      context 'when passing styles and scripts' do
        let(:url_or_html) do
          <<-HTML
            <html>
              <body>
                <h1>Hey there</h1>
                <h2>Konnichiwa</h2>
              </body>
            </html>
          HTML
        end

        context 'when style tag options are specified' do
          let(:options) do
            {
              'styleTagOptions' => [{ 'content' => 'h1 { display: none }' }]
            }
          end

          it { expect(pdf_text_content).to eq 'Konnichiwa' }
        end

        context 'when script tag options are specified' do
          let(:options) do
            {
              'scriptTagOptions' => [{ 'content' => 'document.querySelector("h2").style.display = "none"' }]
            }
          end

          it { expect(pdf_text_content).to eq 'Hey there' }
        end
      end

      shared_examples 'raises navigation timeout error' do |timeout: 1|
        if puppeteer_version_on_or_after? '2.0.0'
          it do
            expect { convert }.to raise_error(
              Grover::JavaScript::TimeoutError,
              "Navigation timeout of #{timeout} ms exceeded"
            )
          end
        else
          it 'times out when launching the browser' do
            expect { convert }.to raise_error(
              Grover::JavaScript::TimeoutError,
              "Navigation Timeout Exceeded: #{timeout}ms exceeded"
            )
          end
        end
      end

      context 'when timeout option is specified' do
        let(:options) { basic_header_footer_options.merge('timeout' => timeout) }

        context 'when the timeout is short' do
          let(:timeout) { 1 }

          it_behaves_like 'raises navigation timeout error'
        end

        context 'when the timeout is long' do
          let(:timeout) { 10_000 }

          it { is_expected.to start_with "%PDF-1.4\n" }
        end

        context 'when the waitForSelector option is provided' do
          let(:url_or_html) do
            <<-HTML
              <html>
                <body></body>

                <script>
                  setTimeout(function() {
                    document.body.innerHTML = '<h1>Hey there</h1>';
                  }, 200);
                </script>
              </html>
            HTML
          end
          let(:options) { basic_header_footer_options.merge('timeout' => timeout, 'waitForSelector' => 'h1') }

          context 'when the timeout is less than the page content load' do
            let(:timeout) { 100 }

            it_behaves_like 'raises navigation timeout error', timeout: 100
          end

          context 'when the timeout is greater than the page content load' do
            let(:timeout) { 2000 }

            it { is_expected.to start_with "%PDF-1.4\n" }
            it { expect(pdf_text_content).to eq "#{date} Hey there #{protocol}://www.example.net/foo/bar 1/1" }
          end
        end
      end

      context 'when launchTimeout option is specified' do
        let(:options) { basic_header_footer_options.merge('launchTimeout' => launch_timeout) }
        let(:launch_timeout) { nil }

        context 'when the launch timeout is short' do
          let(:launch_timeout) { 1 }

          it do
            expect { convert }.to raise_error(
              Grover::JavaScript::TimeoutError,
              'Timed out after 1 ms while waiting for the WS endpoint URL to appear in stdout!'
            )
          end
        end

        context 'when the launch timeout is long' do
          let(:launch_timeout) { 10_000 }

          it { is_expected.to start_with "%PDF-1.4\n" }
        end
      end

      context 'when requestTimeout option is specified' do
        let(:options) { basic_header_footer_options.merge('requestTimeout' => request_timeout, 'timeout' => timeout) }
        let(:timeout) { nil }

        context 'when the request timeout is short' do
          let(:request_timeout) { 1 }

          it_behaves_like 'raises navigation timeout error'

          context 'when the timeout is also specified' do
            let(:timeout) { 10_000 }

            it_behaves_like 'raises navigation timeout error'
          end
        end

        context 'when the request timeout is long' do
          let(:request_timeout) { 10_000 }

          it { is_expected.to start_with "%PDF-1.4\n" }

          context 'when the timeout is also specified (but something much smaller than the request timeout)' do
            let(:timeout) { 1 }

            if puppeteer_version_on_or_after? '10.4.0'
              it 'times out when trying to convert to PDF' do
                error_message = if puppeteer_version_on_or_after?('21')
                                  'Timed out after waiting 1ms'
                                else
                                  'waiting for Page.printToPDF failed: timeout 1ms exceeded'
                                end

                expect { convert }.to raise_error Grover::JavaScript::TimeoutError, error_message
              end
            else
              it { is_expected.to start_with "%PDF-1.4\n" }
            end
          end
        end
      end

      context 'when convertTimeout option is specified' do
        let(:options) { basic_header_footer_options.merge('convertTimeout' => convert_timeout, 'timeout' => timeout) }
        let(:timeout) { nil }

        context 'when the convert timeout is short' do
          let(:convert_timeout) { 1 }

          if puppeteer_version_on_or_after? '10.4.0'
            it 'raises an error when trying to convert to PDF' do
              error_message = if puppeteer_version_on_or_after?('21')
                                'Timed out after waiting 1ms'
                              else
                                'waiting for Page.printToPDF failed: timeout 1ms exceeded'
                              end
              expect { convert }.to raise_error Grover::JavaScript::TimeoutError, error_message
            end
          else
            it { is_expected.to start_with "%PDF-1.4\n" }
          end

          context 'when the timeout is also specified' do
            let(:timeout) { 10_000 }

            if puppeteer_version_on_or_after? '10.4.0'
              it 'uses the convert timeout over the timeout option' do
                error_message = if puppeteer_version_on_or_after?('21')
                                  'Timed out after waiting 1ms'
                                else
                                  'waiting for Page.printToPDF failed: timeout 1ms exceeded'
                                end
                expect { convert }.to raise_error Grover::JavaScript::TimeoutError, error_message
              end
            else
              it { is_expected.to start_with "%PDF-1.4\n" }
            end
          end
        end

        context 'when the convert timeout is long' do
          let(:convert_timeout) { 10_000 }

          it { is_expected.to start_with "%PDF-1.4\n" }

          context 'when the timeout is also specified (but something much smaller than the convert timeout)' do
            let(:timeout) { 1 }

            it_behaves_like 'raises navigation timeout error'
          end
        end
      end

      context 'when javaScriptEnabled option is set' do
        let(:options) { basic_header_footer_options.merge('javaScriptEnabled' => enabled) }

        let(:url_or_html) do
          <<-HTML
            <html>
              <body>
                <script>document.write('output from script tag')</script>
                <noscript>output from noscript tag</noscript>
              </body>
            </html>
          HTML
        end

        context 'when it is true' do
          let(:enabled) { true }

          it { expect(pdf_text_content).to include 'output from script tag' }
          it { expect(pdf_text_content).not_to include 'output from noscript tag' }
        end

        context 'when it is false' do
          let(:enabled) { false }

          it { expect(pdf_text_content).not_to include 'output from script tag' }
          it { expect(pdf_text_content).to include 'output from noscript tag' }
        end
      end

      # < v23 of puppeteer has issues installing the latest firefox versions (bz2 vs xz compression used for packaging)
      if puppeteer_version_on_or_after? '23'
        context 'when specifying Firefox browser' do
          let(:options) { { 'browser' => 'firefox', 'executablePath' => firefox_path } }
          let(:firefox_path) { Dir[File.expand_path('~/.cache/puppeteer/firefox/**/firefox')].last }
          let(:url_or_html) { 'http://localhost:4567/headers' }

          it { expect(pdf_text_content).to match(/Request contained \d+ headers/) }
          it { expect(pdf_text_content).to include '1. host localhost:4567' }
          it { expect(pdf_text_content).to match %r{\d\. user-agent Mozilla/5.0 .* Firefox/} }
        end
      end
    end

    context 'when converting to an image' do
      let(:method) { :screenshot }

      let(:image) { MiniMagick::Image.read convert }

      context 'when passing through a valid URL' do
        let(:url_or_html) { 'http://localhost:4567/cat' }

        # default screenshot is PNG 800w x 600h
        it { expect(convert.unpack('C*')).to start_with "\x89PNG\r\n\x1A\n".unpack('C*') }
        it { expect(image.type).to eq 'PNG' }
        it { expect(image.dimensions).to eq [800, 600] }

        # don't really want to rely on pixel testing the website screenshot
        # so we'll check it's mean colour is roughly what we expect
        it do
          pixel_mean =
            if puppeteer_version_on_or_after?('24.0.0') && puppeteer_version_on_or_before?('24.15.0')
              169.444
            elsif puppeteer_version_on_or_after?('22.9.0')
              140.925
            else
              161.497
            end

          expect(image.data.dig('imageStatistics', MiniMagick.imagemagick7? ? 'Overall' : 'all', 'mean').to_f).
            to be_within(10).of(pixel_mean)
        end

        it_behaves_like 'assigns @debug_output'
      end

      context 'when passing through HTML' do
        let(:url_or_html) { '<html><body style="background-color: blue"></body></html>' }

        it { expect(convert.unpack('C*')).to start_with "\x89PNG\r\n\x1A\n".unpack('C*') }
        it { expect(image.type).to eq 'PNG' }
        it { expect(image.dimensions).to eq [800, 600] }
        it { expect(mean_colour_statistics(image)).to eq %w[0 0 255] }

        it_behaves_like 'assigns @debug_output'
      end

      context 'when using remote browser option with HTML', :remote_browser do
        let(:options) { { browserWsEndpoint: 'ws://localhost:3000' } }
        let(:url_or_html) { '<html><body style="background-color: blue"></body></html>' }

        it { expect(convert.unpack('C*')).to start_with "\x89PNG\r\n\x1A\n".unpack('C*') }
        it { expect(image.type).to eq 'PNG' }
        it { expect(image.dimensions).to eq [800, 600] }
        it { expect(mean_colour_statistics(image)).to eq %w[0 0 255] }
      end

      context 'when HTML requests external assets' do
        let(:url_or_html) do
          <<~HTML
            <html>
              <head>
                <link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/bootstrap@5.1.0/dist/css/bootstrap.min.css"
                      integrity="sha384-KyZXEAg3QhqLMpG8r+8fhAXLRk2vvoC2f3B09zVXn8CA5QIVfZOJ3BCsw2P0p/We"
                      crossorigin="anonymous">
              </head>
              <body class="bg-dark"></body>
            </html>
          HTML
        end

        it { expect(convert.unpack('C*')).to start_with "\x89PNG\r\n\x1A\n".unpack('C*') }
        it { expect(image.type).to eq 'PNG' }
        it { expect(image.dimensions).to eq [800, 600] }
        # If the remote asset hasn't loaded this would just be white. i.e ["255", "255", "255"]
        it { expect(mean_colour_statistics(image)).to eq %w[33 37 41] }
      end

      context 'when passing through clip options to Grover' do
        let(:url_or_html) { '<html><body style="background-color: red"></body></html>' }
        let(:options) { { clip: { x: 0, y: 0, width: 200, height: 100 } } }

        it { expect(convert.unpack('C*')).to start_with "\x89PNG\r\n\x1A\n".unpack('C*') }
        it { expect(image.type).to eq 'PNG' }
        it { expect(image.dimensions).to eq [200, 100] }
        it { expect(mean_colour_statistics(image)).to eq %w[255 0 0] }
      end

      context 'when passing through viewport options to Grover' do
        let(:url_or_html) { '<html><body style="background-color: brown"></body></html>' }
        let(:options) { { viewport: { width: 400, height: 500 } } }

        it { expect(convert.unpack('C*')).to start_with "\x89PNG\r\n\x1A\n".unpack('C*') }
        it { expect(image.type).to eq 'PNG' }
        it { expect(image.dimensions).to eq [400, 500] }
        it { expect(mean_colour_statistics(image)).to eq %w[165 42 42] }
      end

      # Only test `emulateMediaFeatures` if the Puppeteer supports it
      if puppeteer_version_on_or_after? '2.0.0'
        context 'when passing through `media_features` options' do
          let(:url_or_html) do
            <<~HTML
              <html>
                <head>
                  <style>
                    body { background-color: red; }
                    @media (prefers-color-scheme: light) {
                      body { background-color: green; }
                    }
                    @media (prefers-color-scheme: dark) {
                      body { background-color: blue; }
                    }
                  </style>
                </head>
                <body></body>
              </html>
            HTML
          end
          let(:options) do
            { path: 'foo.png', 'mediaFeatures' => [{ 'name' => 'prefers-color-scheme', 'value' => 'dark' }] }
          end

          it { expect(convert.unpack('C*')).to start_with "\x89PNG\r\n\x1A\n".unpack('C*') }
          it { expect(image.type).to eq 'PNG' }
          it { expect(image.dimensions).to eq [800, 600] }
          it { expect(mean_colour_statistics(image)).to eq %w[0 0 255] }
        end
      end

      # Only test `emulateVisionDeficiency` if the Puppeteer supports it
      if puppeteer_version_on_or_after? '3.2.0'
        context 'when vision deficiency is set to `deuteranopia`' do
          let(:url_or_html) { '<html><body style="background-color: red"></body></html>' }
          let(:options) { { 'visionDeficiency' => 'deuteranopia' } }

          it { expect(convert.unpack('C*')).to start_with "\x89PNG\r\n\x1A\n".unpack('C*') }
          it { expect(image.type).to eq 'PNG' }
          it { expect(image.dimensions).to eq [800, 600] }

          # For some reason, Chrome 98+ (v13.1.0+ of Puppeteer) handles deuteranopia vision deficiency differently
          if puppeteer_version_on_or_after? '13.1.0'
            it { expect(mean_colour_statistics(image)).to eq %w[163 144 0] }
          else
            it { expect(mean_colour_statistics(image)).to eq %w[94 71 0] }
          end
        end
      end

      context 'when specifying type of `png`' do
        let(:url_or_html) { '<html><body style="background-color: green"></body></html>' }
        let(:options) { { type: 'png' } }

        it { expect(convert.unpack('C*')).to start_with "\x89PNG\r\n\x1A\n".unpack('C*') }
        it { expect(image.type).to eq 'PNG' }
        it { expect(image.dimensions).to eq [800, 600] }
        it { expect(mean_colour_statistics(image)).to eq %w[0 128 0] }
      end

      context 'when specifying type of `jpeg`' do
        let(:url_or_html) { '<html><body style="background-color: purple"></body></html>' }
        let(:options) { { type: 'jpeg' } }

        it { expect(convert.unpack('C*')).to start_with [0xFF, 0xD8, 0xFF] }
        it { expect(convert[6..9]).to eq 'JFIF' }
        it { expect(convert.unpack('C*')).to end_with [0xFF, 0xD9] }
        it { expect(image.type).to eq 'JPEG' }
        it { expect(image.dimensions).to eq [800, 600] }
        it { expect(mean_colour_statistics(image)).to eq %w[129 0 127] }
      end

      def mean_colour_statistics(image)
        colours = %w[red green blue]
        stats = image.data['channelStatistics']
        colours.map { |colour| stats[colour] || stats[colour.capitalize] }.map { |details| details['mean'].to_s }
      end
    end

    context 'when rendering HTML' do
      let(:method) { :content }

      let(:url_or_html) do
        <<-HTML
          <html>
            <head></head>
            <body>
              <h1>Hey there</h1>
              <h2>Konnichiwa</h2>
            </body>
          </html>
        HTML
      end

      let(:options) do
        {
          'scriptTagOptions' => [{ 'content' => 'document.querySelector("h2").remove()' }]
        }
      end
      let(:script_type) { puppeteer_version_on_or_after?('17.1.0') ? 'text/javascript' : '' }

      it 'returns the rendered HTML' do
        expect(Grover::Utils.squish(convert)).to eq(
          Grover::Utils.squish(
            <<-HTML
              <html><head><script type="#{script_type}">document.querySelector("h2").remove()</script></head>
              <body>
                <h1>Hey there</h1>
              </body></html>
            HTML
          )
        )
      end
    end
  end

  describe '#debug_output' do
    subject(:debug_output) { processor.debug_output }

    it { is_expected.to be_nil }

    context 'when there is debug output assigned' do
      before { processor.instance_variable_set :@debug_output, ['interesting result'] }

      it { is_expected.to eq ['interesting result'] }
    end
  end
end
