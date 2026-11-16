namespace :geography do
  desc "Import an offline geo.api.gouv.fr communes JSON file"
  task :import, [ :path ] => :environment do |_task, args|
    raise ArgumentError, "Provide the municipality JSON file path" if args[:path].blank?

    result = MunicipalityImport.call(path: args[:path])
    puts "Imported: #{result[:imported]}; without coordinates: #{result[:skipped_without_coordinates]}"
  end
end
