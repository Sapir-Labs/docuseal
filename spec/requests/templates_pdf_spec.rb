# frozen_string_literal: true

require 'base64'
require 'digest'

describe 'Templates PDF Sync API (Sapir Approach A)' do
  let(:account) { create(:account) }
  let(:author) { create(:user, account:) }
  let(:headers) { { 'x-auth-token' => author.access_token.token } }
  let(:sample_pdf_path) { Rails.root.join('spec/fixtures/files/sample-document.pdf') }
  let(:pdf_bytes) do
    if File.exist?(sample_pdf_path)
      File.binread(sample_pdf_path)
    else
      "%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Count 1/Kids[3 0 R]>>endobj\n3 0 obj<</Type/Page/MediaBox[0 0 612 792]/Parent 2 0 R>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n".b
    end
  end
  let(:pdf_sha256) { Digest::SHA256.hexdigest(pdf_bytes) }

  describe 'POST /api/templates/pdf' do
    it 'rejects unauthenticated requests' do
      post '/api/templates/pdf', params: { name: 'MSA v1', pdf_base64: Base64.strict_encode64(pdf_bytes) }, as: :json

      expect(response).to have_http_status(:unauthorized)
    end

    it 'rejects non-PDF payloads' do
      post '/api/templates/pdf',
           headers:,
           params: { name: 'Bad file', pdf_base64: Base64.strict_encode64('not a pdf') },
           as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body['error']).to match(/not a valid PDF/i)
    end

    it 'rejects payloads whose SHA-256 does not match expected_sha256' do
      post '/api/templates/pdf',
           headers:,
           params: {
             name: 'MSA v1',
             pdf_base64: Base64.strict_encode64(pdf_bytes),
             expected_sha256: '0' * 64
           },
           as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body['error']).to match(/SHA-256 mismatch/i)
    end

    it 'creates a template with SHA-256 parity, shared_link disabled, and edit_url' do
      post '/api/templates/pdf',
           headers:,
           params: {
             name: 'Master Services Agreement v2',
             file_name: 'msa-v2.pdf',
             external_id: 'sapir-tpl-uuid-2',
             expected_sha256: pdf_sha256,
             pdf_base64: Base64.strict_encode64(pdf_bytes)
           },
           as: :json

      expect(response).to have_http_status(:created)
      body = response.parsed_body
      expect(body['name']).to eq('Master Services Agreement v2')
      expect(body['external_id']).to eq('sapir-tpl-uuid-2')
      expect(body['shared_link']).to eq(false)
      expect(body['sha256']).to eq(pdf_sha256)
      expect(body['edit_url']).to include("/templates/#{body['id']}/edit")
    end
  end
end
